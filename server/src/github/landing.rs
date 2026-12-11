//! Landing a pull request: whether and how it can merge, the stack of pull
//! requests it sits in, and the merge actions GitHub offers on it. Everything
//! runs through GraphQL, whose refusals carry GitHub's own reason.

use std::collections::HashSet;

use futures::{StreamExt, stream};
use serde::{Deserialize, Serialize, de::IgnoredAny};

use crate::{
    error::{AppError, AppResult},
    types::{Oid, RepositorySlug},
};

use super::{GitHub, PullTarget};

/// Pull requests a stack shows on each side of the current one.
const MAX_STACK: usize = 12;

const STATUS_QUERY: &str = "query HunkerPullStatus($owner: String!, $repo: String!, $number: Int!) { repository(owner: $owner, name: $repo) { viewerPermission mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed autoMergeAllowed viewerDefaultMergeMethod pullRequest(number: $number) { id number title state isDraft mergeStateStatus isInMergeQueue mergeQueueEntry { position } autoMergeRequest { mergeMethod } headRefName baseRefName } } }";

const QUEUE_QUERY: &str = "query HunkerMergeQueue($owner: String!, $repo: String!, $branch: String!) { repository(owner: $owner, name: $repo) { mergeQueue(branch: $branch) { id } } }";

/// Open pull requests whose head is `branch`: the one a stacked pull request sits on.
const PARENTS_QUERY: &str = "query HunkerStackParents($owner: String!, $repo: String!, $branch: String!) { repository(owner: $owner, name: $repo) { pullRequests(headRefName: $branch, states: OPEN, first: 5) { nodes { number title isDraft isCrossRepository baseRefName headRefName } } } }";

/// Open pull requests whose base is `branch`: the ones stacked on it.
const CHILDREN_QUERY: &str = "query HunkerStackChildren($owner: String!, $repo: String!, $branch: String!) { repository(owner: $owner, name: $repo) { pullRequests(baseRefName: $branch, states: OPEN, first: 10) { nodes { number title isDraft isCrossRepository baseRefName headRefName } } } }";

const MERGE_MUTATION: &str = "mutation HunkerMerge($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID!) { mergePullRequest(input: { pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head }) { clientMutationId } }";

const AUTO_MERGE_MUTATION: &str = "mutation HunkerAutoMerge($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID!) { enablePullRequestAutoMerge(input: { pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head }) { clientMutationId } }";

/// On a queue-protected branch, auto-merge means "add to the queue once requirements pass",
/// and the queue decides the merge method.
const ENQUEUE_WHEN_READY_MUTATION: &str = "mutation HunkerEnqueueWhenReady($id: ID!, $head: GitObjectID!) { enablePullRequestAutoMerge(input: { pullRequestId: $id, expectedHeadOid: $head }) { clientMutationId } }";

const ENQUEUE_MUTATION: &str = "mutation HunkerEnqueue($id: ID!, $head: GitObjectID!) { enqueuePullRequest(input: { pullRequestId: $id, expectedHeadOid: $head }) { clientMutationId } }";

const DISABLE_AUTO_MERGE_MUTATION: &str = "mutation HunkerDisableAutoMerge($id: ID!) { disablePullRequestAutoMerge(input: { pullRequestId: $id }) { clientMutationId } }";

const DEQUEUE_MUTATION: &str = "mutation HunkerDequeue($id: ID!) { dequeuePullRequest(input: { id: $id }) { clientMutationId } }";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum MergeMethod {
    Merge,
    Squash,
    Rebase,
}

/// Whether GitHub's requirements let the pull request merge now.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Readiness {
    Ready,
    /// The base moved on and the branch must be updated first.
    Behind,
    /// Required reviews or checks are missing.
    Blocked,
    /// GitHub is still computing mergeability, or checks are running.
    Pending,
    Conflicts,
}

/// What landing an open pull request takes, given its readiness and the
/// repository's rules.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub enum Landing {
    /// Merge now. The viewer's default method comes first.
    Merge { methods: Vec<MergeMethod> },
    /// Merge automatically once requirements pass.
    AutoMerge { methods: Vec<MergeMethod> },
    /// Add to the base branch's merge queue now.
    Enqueue,
    /// Join the merge queue once requirements pass.
    EnqueueWhenReady,
    /// Nothing the viewer can start: conflicts, or a requirement auto-merge cannot wait for.
    Unavailable,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub enum MergeState {
    Merged,
    Closed,
    /// The viewer cannot merge in this repository.
    ReadOnly,
    Draft,
    Queued {
        position: Option<u32>,
    },
    AutoMergeEnabled {
        method: Option<MergeMethod>,
    },
    Open {
        readiness: Readiness,
        landing: Landing,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum PullStage {
    Open,
    Draft,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StackEntry {
    pub number: u32,
    pub title: String,
    pub stage: PullStage,
}

/// Open pull requests chained by branch: each one's base is the previous one's
/// head. `pulls` runs from the one on `trunk` up, and includes the current one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Stack {
    pub trunk: String,
    pub pulls: Vec<StackEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PullStatus {
    pub merge: MergeState,
    pub stack: Stack,
}

/// A landing action the reviewer chose. Every action that merges is pinned to
/// the head the reviewer read, so GitHub refuses it if the branch moved.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub enum MergeAction {
    Merge { method: MergeMethod },
    AutoMerge { method: MergeMethod },
    Enqueue,
    EnqueueWhenReady,
    DisableAutoMerge,
    Dequeue,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum QueueRule {
    Required,
    NotRequired,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(from = "bool")]
enum AutoMergeRule {
    Allowed,
    NotAllowed,
}

impl From<bool> for AutoMergeRule {
    fn from(allowed: bool) -> Self {
        if allowed {
            Self::Allowed
        } else {
            Self::NotAllowed
        }
    }
}

impl GitHub {
    pub async fn pull_status(&self, target: &PullTarget) -> AppResult<PullStatus> {
        let (repository, pull) = self.status_nodes(target).await?;
        let slug = &target.repository;
        let (queue, parents, children) = futures::try_join!(
            self.queue_rule(slug, &pull.base_ref_name),
            self.parents(slug, &pull.base_ref_name, pull.number),
            self.children(slug, &pull.head_ref_name, pull.number),
        )?;
        let current = StackEntry {
            number: pull.number,
            title: pull.title.clone(),
            stage: stage(pull.is_draft),
        };
        Ok(PullStatus {
            merge: merge_state(&repository, &pull, queue),
            stack: Stack {
                trunk: parents
                    .first()
                    .map_or(&pull.base_ref_name, |bottom| &bottom.base_ref_name)
                    .clone(),
                pulls: parents
                    .into_iter()
                    .map(StackNode::entry)
                    .chain([current])
                    .chain(children.into_iter().map(StackNode::entry))
                    .collect(),
            },
        })
    }

    /// Runs `action` against the pull request, then reads its status again.
    pub async fn land(
        &self,
        target: &PullTarget,
        head: &Oid,
        action: MergeAction,
    ) -> AppResult<PullStatus> {
        let (_, pull) = self.status_nodes(target).await?;
        let id = pull.id.as_str();
        let _: IgnoredAny = match action {
            MergeAction::Merge { method } => {
                self.graphql(MERGE_MUTATION, MethodVariables { id, method, head })
                    .await?
            }
            MergeAction::AutoMerge { method } => {
                self.graphql(AUTO_MERGE_MUTATION, MethodVariables { id, method, head })
                    .await?
            }
            MergeAction::Enqueue => {
                self.graphql(ENQUEUE_MUTATION, HeadVariables { id, head })
                    .await?
            }
            MergeAction::EnqueueWhenReady => {
                self.graphql(ENQUEUE_WHEN_READY_MUTATION, HeadVariables { id, head })
                    .await?
            }
            MergeAction::DisableAutoMerge => {
                self.graphql(DISABLE_AUTO_MERGE_MUTATION, IdVariables { id })
                    .await?
            }
            MergeAction::Dequeue => self.graphql(DEQUEUE_MUTATION, IdVariables { id }).await?,
        };
        self.pull_status(target).await
    }

    async fn status_nodes(&self, target: &PullTarget) -> AppResult<(RepositoryNode, PullNode)> {
        let data: StatusData = self
            .graphql(
                STATUS_QUERY,
                PullVariables {
                    owner: target.repository.owner(),
                    repo: target.repository.name(),
                    number: target.number.as_u32(),
                },
            )
            .await?;
        let StatusRepository {
            repository,
            pull_request,
        } = data
            .repository
            .ok_or_else(|| AppError::not_found("GitHub could not find this repository."))?;
        let pull = pull_request
            .ok_or_else(|| AppError::not_found("GitHub could not find this pull request."))?;
        Ok((repository, pull))
    }

    async fn queue_rule(&self, slug: &RepositorySlug, base: &str) -> AppResult<QueueRule> {
        let data: QueueData = self
            .graphql(QUEUE_QUERY, BranchVariables::new(slug, base))
            .await?;
        Ok(
            match data
                .repository
                .and_then(|repository| repository.merge_queue)
            {
                Some(IgnoredAny) => QueueRule::Required,
                None => QueueRule::NotRequired,
            },
        )
    }

    async fn stack_page(
        &self,
        query: &'static str,
        slug: &RepositorySlug,
        branch: &str,
    ) -> AppResult<Vec<StackNode>> {
        let data: StackData = self
            .graphql(query, BranchVariables::new(slug, branch))
            .await?;
        Ok(data
            .repository
            .map(|repository| repository.pull_requests.nodes)
            .unwrap_or_default())
    }

    /// The pull requests below `current`, from the one on trunk up.
    async fn parents(
        &self,
        slug: &RepositorySlug,
        base: &str,
        current: u32,
    ) -> AppResult<Vec<StackNode>> {
        let below = stream::unfold(
            Some((base.to_owned(), HashSet::from([current]))),
            |state| async move {
                let (branch, mut seen) = state?;
                // A parent must come from this repository: a fork's branch of the same
                // name is a different branch.
                let parent = match self.stack_page(PARENTS_QUERY, slug, &branch).await {
                    Ok(nodes) => nodes
                        .into_iter()
                        .find(|node| !node.is_cross_repository && seen.insert(node.number)),
                    Err(error) => return Some((Err(error), None)),
                };
                let parent = parent?;
                let next = (seen.len() <= MAX_STACK).then(|| (parent.base_ref_name.clone(), seen));
                Some((Ok(parent), next))
            },
        )
        .collect::<Vec<_>>()
        .await;
        below.into_iter().rev().collect()
    }

    /// The pull requests stacked on `current`, nearest first.
    async fn children(
        &self,
        slug: &RepositorySlug,
        head: &str,
        current: u32,
    ) -> AppResult<Vec<StackNode>> {
        let above = stream::unfold(
            Some((vec![head.to_owned()], HashSet::from([current]))),
            |state| async move {
                let (mut pending, mut seen) = state?;
                let branch = pending.pop()?;
                let nodes = match self.stack_page(CHILDREN_QUERY, slug, &branch).await {
                    Ok(nodes) => nodes,
                    Err(error) => return Some((Err(error), None)),
                };
                let fresh: Vec<StackNode> = nodes
                    .into_iter()
                    .filter(|node| seen.insert(node.number))
                    .collect();
                pending.extend(fresh.iter().rev().map(|node| node.head_ref_name.clone()));
                let next = (seen.len() <= MAX_STACK).then_some((pending, seen));
                Some((Ok(fresh), next))
            },
        )
        .collect::<Vec<_>>()
        .await;
        Ok(above
            .into_iter()
            .collect::<AppResult<Vec<_>>>()?
            .into_iter()
            .flatten()
            .collect())
    }
}

fn stage(is_draft: bool) -> PullStage {
    if is_draft {
        PullStage::Draft
    } else {
        PullStage::Open
    }
}

fn merge_state(repository: &RepositoryNode, pull: &PullNode, queue: QueueRule) -> MergeState {
    match (pull.state, repository.viewer_permission) {
        (PullState::Merged, _) => MergeState::Merged,
        (PullState::Closed, _) => MergeState::Closed,
        (PullState::Open, Some(Permission::Read | Permission::Triage) | None) => {
            MergeState::ReadOnly
        }
        (PullState::Open, Some(Permission::Write | Permission::Maintain | Permission::Admin)) => {
            if pull.is_draft {
                MergeState::Draft
            } else if pull.is_in_merge_queue {
                MergeState::Queued {
                    position: pull
                        .merge_queue_entry
                        .as_ref()
                        .and_then(|entry| entry.position),
                }
            } else if let Some(request) = &pull.auto_merge_request {
                MergeState::AutoMergeEnabled {
                    method: request.merge_method,
                }
            } else {
                let readiness = readiness(pull.merge_state_status);
                MergeState::Open {
                    readiness,
                    landing: landing(
                        readiness,
                        queue,
                        repository.auto_merge,
                        repository.methods(),
                    ),
                }
            }
        }
    }
}

fn readiness(status: MergeStateStatus) -> Readiness {
    match status {
        // UNSTABLE: only checks that are not required failed.
        MergeStateStatus::Clean | MergeStateStatus::HasHooks | MergeStateStatus::Unstable => {
            Readiness::Ready
        }
        MergeStateStatus::Behind => Readiness::Behind,
        MergeStateStatus::Blocked => Readiness::Blocked,
        MergeStateStatus::Dirty => Readiness::Conflicts,
        MergeStateStatus::Draft | MergeStateStatus::Unknown => Readiness::Pending,
    }
}

fn landing(
    readiness: Readiness,
    queue: QueueRule,
    auto_merge: AutoMergeRule,
    methods: Vec<MergeMethod>,
) -> Landing {
    match (readiness, queue, auto_merge) {
        (Readiness::Conflicts, _, _) => Landing::Unavailable,
        (_, QueueRule::NotRequired, _) if methods.is_empty() => Landing::Unavailable,
        (Readiness::Ready, QueueRule::Required, _) => Landing::Enqueue,
        (Readiness::Ready, QueueRule::NotRequired, _) => Landing::Merge { methods },
        (
            Readiness::Behind | Readiness::Blocked | Readiness::Pending,
            QueueRule::Required,
            AutoMergeRule::Allowed,
        ) => Landing::EnqueueWhenReady,
        (
            Readiness::Behind | Readiness::Blocked | Readiness::Pending,
            QueueRule::NotRequired,
            AutoMergeRule::Allowed,
        ) => Landing::AutoMerge { methods },
        (
            Readiness::Behind | Readiness::Blocked | Readiness::Pending,
            _,
            AutoMergeRule::NotAllowed,
        ) => Landing::Unavailable,
    }
}

#[derive(Serialize)]
struct PullVariables<'a> {
    owner: &'a str,
    repo: &'a str,
    number: u32,
}

#[derive(Serialize)]
struct BranchVariables<'a> {
    owner: &'a str,
    repo: &'a str,
    branch: &'a str,
}

impl<'a> BranchVariables<'a> {
    fn new(slug: &'a RepositorySlug, branch: &'a str) -> Self {
        Self {
            owner: slug.owner(),
            repo: slug.name(),
            branch,
        }
    }
}

#[derive(Serialize)]
struct IdVariables<'a> {
    id: &'a str,
}

#[derive(Serialize)]
struct HeadVariables<'a> {
    id: &'a str,
    head: &'a Oid,
}

#[derive(Serialize)]
struct MethodVariables<'a> {
    id: &'a str,
    method: MergeMethod,
    head: &'a Oid,
}

#[derive(Deserialize)]
struct StatusData {
    repository: Option<StatusRepository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StatusRepository {
    #[serde(flatten)]
    repository: RepositoryNode,
    pull_request: Option<PullNode>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RepositoryNode {
    viewer_permission: Option<Permission>,
    merge_commit_allowed: bool,
    squash_merge_allowed: bool,
    rebase_merge_allowed: bool,
    #[serde(rename = "autoMergeAllowed")]
    auto_merge: AutoMergeRule,
    viewer_default_merge_method: MergeMethod,
}

impl RepositoryNode {
    /// The methods the repository allows, the viewer's default first.
    fn methods(&self) -> Vec<MergeMethod> {
        let allowed = [
            (MergeMethod::Merge, self.merge_commit_allowed),
            (MergeMethod::Squash, self.squash_merge_allowed),
            (MergeMethod::Rebase, self.rebase_merge_allowed),
        ];
        let default = self.viewer_default_merge_method;
        allowed
            .iter()
            .filter(|(method, allowed)| *allowed && *method == default)
            .chain(
                allowed
                    .iter()
                    .filter(|(method, allowed)| *allowed && *method != default),
            )
            .map(|(method, _)| *method)
            .collect()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
enum Permission {
    Read,
    Triage,
    Write,
    Maintain,
    Admin,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
enum PullState {
    Open,
    Closed,
    Merged,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
enum MergeStateStatus {
    Behind,
    Blocked,
    Clean,
    Dirty,
    Draft,
    HasHooks,
    Unstable,
    // GitHub documents UNKNOWN for "still computing"; a value added later reads the same.
    #[serde(other)]
    Unknown,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PullNode {
    id: String,
    number: u32,
    title: String,
    state: PullState,
    is_draft: bool,
    merge_state_status: MergeStateStatus,
    is_in_merge_queue: bool,
    merge_queue_entry: Option<QueueEntry>,
    auto_merge_request: Option<AutoMergeRequest>,
    head_ref_name: String,
    base_ref_name: String,
}

#[derive(Deserialize)]
struct QueueEntry {
    position: Option<u32>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AutoMergeRequest {
    merge_method: Option<MergeMethod>,
}

#[derive(Deserialize)]
struct QueueData {
    repository: Option<QueueRepository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct QueueRepository {
    merge_queue: Option<IgnoredAny>,
}

#[derive(Deserialize)]
struct StackData {
    repository: Option<StackRepository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StackRepository {
    pull_requests: StackNodes,
}

#[derive(Deserialize)]
struct StackNodes {
    nodes: Vec<StackNode>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StackNode {
    number: u32,
    title: String,
    is_draft: bool,
    is_cross_repository: bool,
    base_ref_name: String,
    head_ref_name: String,
}

impl StackNode {
    fn entry(self) -> StackEntry {
        StackEntry {
            number: self.number,
            title: self.title,
            stage: stage(self.is_draft),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const WAITING: [Readiness; 3] = [Readiness::Behind, Readiness::Blocked, Readiness::Pending];

    fn methods() -> Vec<MergeMethod> {
        vec![MergeMethod::Squash, MergeMethod::Rebase]
    }

    #[test]
    fn landing_follows_readiness_and_repository_rules() {
        for queue in [QueueRule::Required, QueueRule::NotRequired] {
            for auto in [AutoMergeRule::Allowed, AutoMergeRule::NotAllowed] {
                assert_eq!(
                    landing(Readiness::Conflicts, queue, auto, methods()),
                    Landing::Unavailable
                );
            }
        }
        assert_eq!(
            landing(
                Readiness::Ready,
                QueueRule::NotRequired,
                AutoMergeRule::NotAllowed,
                methods()
            ),
            Landing::Merge { methods: methods() }
        );
        assert_eq!(
            landing(
                Readiness::Ready,
                QueueRule::Required,
                AutoMergeRule::NotAllowed,
                methods()
            ),
            Landing::Enqueue
        );
        for readiness in WAITING {
            assert_eq!(
                landing(
                    readiness,
                    QueueRule::NotRequired,
                    AutoMergeRule::Allowed,
                    methods()
                ),
                Landing::AutoMerge { methods: methods() }
            );
            assert_eq!(
                landing(
                    readiness,
                    QueueRule::Required,
                    AutoMergeRule::Allowed,
                    methods()
                ),
                Landing::EnqueueWhenReady
            );
            for queue in [QueueRule::Required, QueueRule::NotRequired] {
                assert_eq!(
                    landing(readiness, queue, AutoMergeRule::NotAllowed, methods()),
                    Landing::Unavailable
                );
            }
        }
        assert_eq!(
            landing(
                Readiness::Ready,
                QueueRule::NotRequired,
                AutoMergeRule::Allowed,
                vec![]
            ),
            Landing::Unavailable
        );
    }

    #[test]
    fn readiness_reads_github_merge_state() {
        assert_eq!(readiness(MergeStateStatus::Unstable), Readiness::Ready);
        assert_eq!(readiness(MergeStateStatus::HasHooks), Readiness::Ready);
        assert_eq!(readiness(MergeStateStatus::Dirty), Readiness::Conflicts);
        assert_eq!(readiness(MergeStateStatus::Unknown), Readiness::Pending);
        assert_eq!(
            serde_json::from_str::<MergeStateStatus>(r#""SOMETHING_NEW""#).unwrap(),
            MergeStateStatus::Unknown
        );
    }

    fn repository(permission: Option<Permission>) -> RepositoryNode {
        RepositoryNode {
            viewer_permission: permission,
            merge_commit_allowed: false,
            squash_merge_allowed: true,
            rebase_merge_allowed: true,
            auto_merge: AutoMergeRule::Allowed,
            viewer_default_merge_method: MergeMethod::Rebase,
        }
    }

    fn pull() -> PullNode {
        PullNode {
            id: "PR_1".to_owned(),
            number: 7,
            title: "Add widgets".to_owned(),
            state: PullState::Open,
            is_draft: false,
            merge_state_status: MergeStateStatus::Clean,
            is_in_merge_queue: false,
            merge_queue_entry: None,
            auto_merge_request: None,
            head_ref_name: "feature".to_owned(),
            base_ref_name: "main".to_owned(),
        }
    }

    #[test]
    fn merge_state_checks_state_then_permission_then_progress() {
        let writer = repository(Some(Permission::Write));
        assert_eq!(
            merge_state(
                &writer,
                &PullNode {
                    state: PullState::Merged,
                    ..pull()
                },
                QueueRule::NotRequired
            ),
            MergeState::Merged
        );
        assert_eq!(
            merge_state(
                &repository(Some(Permission::Read)),
                &pull(),
                QueueRule::NotRequired
            ),
            MergeState::ReadOnly
        );
        assert_eq!(
            merge_state(
                &writer,
                &PullNode {
                    is_draft: true,
                    ..pull()
                },
                QueueRule::NotRequired
            ),
            MergeState::Draft
        );
        assert_eq!(
            merge_state(
                &writer,
                &PullNode {
                    is_in_merge_queue: true,
                    merge_queue_entry: Some(QueueEntry { position: Some(2) }),
                    ..pull()
                },
                QueueRule::Required
            ),
            MergeState::Queued { position: Some(2) }
        );
        // The viewer's default method leads; disallowed methods are left out.
        assert_eq!(
            merge_state(&writer, &pull(), QueueRule::NotRequired),
            MergeState::Open {
                readiness: Readiness::Ready,
                landing: Landing::Merge {
                    methods: vec![MergeMethod::Rebase, MergeMethod::Squash]
                }
            }
        );
    }

    #[test]
    fn merge_actions_decode_from_the_elm_contract() {
        assert_eq!(
            serde_json::from_str::<MergeAction>(r#"{"_tag":"Merge","method":"SQUASH"}"#).unwrap(),
            MergeAction::Merge {
                method: MergeMethod::Squash
            }
        );
        assert_eq!(
            serde_json::from_str::<MergeAction>(r#"{"_tag":"Dequeue"}"#).unwrap(),
            MergeAction::Dequeue
        );
    }
}
