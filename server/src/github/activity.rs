//! Viewer-specific state must never enter an immutable diff cache.
use super::{GitHub, PullTarget, reviews::ReviewId};
use crate::{
    error::{AppError, AppResult},
    types::{Oid, RelativePath, Timestamp},
};
use serde::{Deserialize, Serialize};

const ACTIVITY: &str = r"
query ReviewActivity($owner:String!, $repo:String!, $number:Int!, $events:String, $files:String, $checks:String, $readEvents:Boolean!, $readFiles:Boolean!, $readChecks:Boolean!) {
 repository(owner:$owner,name:$repo) {
  pullRequest(number:$number) {
    headRefOid
    files(first:100,after:$files) @include(if:$readFiles) {
      nodes { path viewerViewedState } pageInfo { hasNextPage endCursor }
    }
    timelineItems(first:100,after:$events,itemTypes:[ISSUE_COMMENT,PULL_REQUEST_REVIEW,PULL_REQUEST_COMMIT,MERGED_EVENT,CLOSED_EVENT,REOPENED_EVENT,READY_FOR_REVIEW_EVENT,HEAD_REF_FORCE_PUSHED_EVENT,REVIEW_REQUESTED_EVENT]) @include(if:$readEvents) {
      pageInfo { hasNextPage endCursor }
      nodes {
        __typename
        ... on IssueComment { author { login } createdAt bodyHtml: bodyHTML url }
        ... on PullRequestReview { fullDatabaseId author { login } submittedAt bodyHtml: bodyHTML url state viewerDidAuthor commit { oid } }
        ... on PullRequestCommit { commit { oid committedDate messageHeadline author { name } } }
        ... on MergedEvent { actor { login } createdAt }
        ... on ClosedEvent { actor { login } createdAt }
        ... on ReopenedEvent { actor { login } createdAt }
        ... on ReadyForReviewEvent { actor { login } createdAt }
        ... on HeadRefForcePushedEvent { actor { login } createdAt }
        ... on ReviewRequestedEvent { actor { login } createdAt }
      }
    }
    commits(last:1) @include(if:$readChecks) { nodes { commit { statusCheckRollup {
      contexts(first:100,after:$checks) {
        pageInfo { hasNextPage endCursor }
        nodes {
          __typename
          ... on CheckRun { name status conclusion url }
          ... on StatusContext { context state targetUrl }
        }
      }
    } } } }
  }
 }
}";

#[derive(Deserialize)]
struct Data {
    repository: Repository,
}
#[derive(Deserialize)]
struct Repository {
    #[serde(rename = "pullRequest")]
    pull: Page,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Page {
    head_ref_oid: Oid,
    files: Option<Connection<ViewedFile>>,
    timeline_items: Option<Connection<Item>>,
    commits: Option<Commits>,
}
#[derive(Deserialize)]
struct Commits {
    nodes: Vec<CommitNode>,
}
#[derive(Deserialize)]
struct CommitNode {
    commit: Checks,
}
#[derive(Deserialize)]
struct Checks {
    #[serde(rename = "statusCheckRollup")]
    rollup: Option<Rollup>,
}
#[derive(Deserialize)]
struct Rollup {
    contexts: Connection<Context>,
}
#[derive(Deserialize)]
#[serde(tag = "__typename", rename_all_fields = "camelCase")]
enum Context {
    CheckRun {
        name: String,
        status: String,
        conclusion: Option<String>,
        url: String,
    },
    StatusContext {
        context: String,
        state: String,
        target_url: Option<String>,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Connection<T> {
    nodes: Vec<T>,
    page_info: PageInfo,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PageInfo {
    has_next_page: bool,
    end_cursor: Option<String>,
}

#[derive(Deserialize, Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "UPPERCASE")]
pub enum ViewState {
    Viewed,
    Dismissed,
    Unviewed,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ViewedFile {
    pub path: RelativePath,
    pub viewer_viewed_state: ViewState,
}

#[derive(Deserialize)]
struct Actor {
    login: String,
}
fn author(actor: Option<Actor>) -> String {
    actor.map_or_else(|| "ghost".into(), |actor| actor.login)
}
#[derive(Deserialize)]
struct CommitId {
    oid: Oid,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Commit {
    oid: Oid,
    message_headline: String,
    committed_date: Timestamp,
    author: Option<Author>,
}
#[derive(Deserialize)]
struct Author {
    name: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "__typename", rename_all_fields = "camelCase")]
enum Item {
    IssueComment {
        author: Option<Actor>,
        created_at: Timestamp,
        body_html: String,
        url: String,
    },
    PullRequestReview {
        full_database_id: Option<String>,
        author: Option<Actor>,
        submitted_at: Option<Timestamp>,
        body_html: String,
        url: String,
        state: String,
        viewer_did_author: bool,
        commit: Option<CommitId>,
    },
    PullRequestCommit {
        commit: Commit,
    },
    MergedEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
    ClosedEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
    ReopenedEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
    ReadyForReviewEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
    HeadRefForcePushedEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
    ReviewRequestedEvent {
        actor: Option<Actor>,
        created_at: Timestamp,
    },
}

#[derive(Serialize)]
pub struct Event {
    pub author: String,
    pub at: Timestamp,
    #[serde(flatten)]
    pub detail: Detail,
}
#[derive(Serialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub enum Detail {
    Comment {
        body_html: String,
        url: String,
    },
    Review {
        id: Option<ReviewId>,
        body_html: String,
        state: String,
        url: String,
    },
    Commit {
        oid: Oid,
        title: String,
    },
    Action {
        label: &'static str,
    },
}

impl Item {
    fn event(self) -> Option<Event> {
        let action = |actor, at, label| Event {
            author: author(actor),
            at,
            detail: Detail::Action { label },
        };
        Some(match self {
            Self::IssueComment {
                author: actor,
                created_at,
                body_html,
                url,
            } => Event {
                author: author(actor),
                at: created_at,
                detail: Detail::Comment { body_html, url },
            },
            Self::PullRequestReview {
                full_database_id,
                author: actor,
                submitted_at,
                body_html,
                state,
                url,
                ..
            } => Event {
                author: author(actor),
                at: submitted_at?,
                detail: Detail::Review {
                    id: full_database_id.as_deref().and_then(ReviewId::parse),
                    body_html,
                    url,
                    state,
                },
            },
            Self::PullRequestCommit { commit } => Event {
                author: commit
                    .author
                    .and_then(|a| a.name)
                    .unwrap_or_else(|| "GitHub".into()),
                at: commit.committed_date,
                detail: Detail::Commit {
                    oid: commit.oid,
                    title: commit.message_headline,
                },
            },
            Self::MergedEvent { actor, created_at } => {
                action(actor, created_at, "merged this pull request")
            }
            Self::ClosedEvent { actor, created_at } => {
                action(actor, created_at, "closed this pull request")
            }
            Self::ReopenedEvent { actor, created_at } => {
                action(actor, created_at, "reopened this pull request")
            }
            Self::ReadyForReviewEvent { actor, created_at } => action(
                actor,
                created_at,
                "marked this pull request ready for review",
            ),
            Self::HeadRefForcePushedEvent { actor, created_at } => {
                action(actor, created_at, "force-pushed this branch")
            }
            Self::ReviewRequestedEvent { actor, created_at } => {
                action(actor, created_at, "requested a review")
            }
        })
    }
}

#[derive(Serialize)]
pub struct Check {
    pub name: String,
    pub state: String,
    pub url: Option<String>,
}
impl From<Context> for Check {
    fn from(value: Context) -> Self {
        match value {
            Context::CheckRun {
                name,
                status,
                conclusion,
                url,
            } => Self {
                name,
                state: conclusion.unwrap_or(status),
                url: Some(url),
            },
            Context::StatusContext {
                context,
                state,
                target_url,
            } => Self {
                name: context,
                state,
                url: target_url,
            },
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Activity {
    pub head_oid: Oid,
    pub last_review: Option<Oid>,
    pub files: Vec<ViewedFile>,
    pub events: Vec<Event>,
    pub checks: Vec<Check>,
}

#[derive(Default)]
enum Cursor {
    #[default]
    First,
    After(String),
    Done,
}
impl Cursor {
    fn value(&self) -> Option<&str> {
        match self {
            Self::After(cursor) => Some(cursor),
            Self::Done | Self::First => None,
        }
    }
    fn reading(&self) -> bool {
        !matches!(self, Self::Done)
    }
    fn read<T>(&mut self, page: Option<Connection<T>>) -> AppResult<Vec<T>> {
        let Some(connection) = page else {
            *self = Self::Done;
            return Ok(vec![]);
        };
        *self = if connection.page_info.has_next_page {
            Self::After(
                connection
                    .page_info
                    .end_cursor
                    .ok_or_else(|| AppError::upstream("Missing pull request page cursor."))?,
            )
        } else {
            Self::Done
        };
        Ok(connection.nodes)
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Variables<'a> {
    owner: &'a str,
    repo: &'a str,
    number: u32,
    events: Option<&'a str>,
    files: Option<&'a str>,
    checks: Option<&'a str>,
    read_events: bool,
    read_files: bool,
    read_checks: bool,
}

impl GitHub {
    pub async fn activity(&self, target: &PullTarget, head: Oid) -> AppResult<Activity> {
        let (mut events, mut files, mut checks) = (Cursor::First, Cursor::First, Cursor::First);
        let mut items = Vec::new();
        let mut result = Activity {
            head_oid: head,
            last_review: None,
            files: vec![],
            events: vec![],
            checks: vec![],
        };
        while events.reading() || files.reading() || checks.reading() {
            let variables = Variables {
                owner: target.repository.owner(),
                repo: target.repository.name(),
                number: target.number.as_u32(),
                events: events.value(),
                files: files.value(),
                checks: checks.value(),
                read_events: events.reading(),
                read_files: files.reading(),
                read_checks: checks.reading(),
            };
            let data: Data = self.graphql(ACTIVITY, variables).await?;
            let pull = data.repository.pull;
            if pull.head_ref_oid != result.head_oid {
                return Err(AppError::conflict(
                    "This PR has new commits. Refresh to see the latest activity.",
                ));
            }
            items.extend(events.read(pull.timeline_items)?);
            result.files.extend(files.read(pull.files)?);
            let contexts = pull
                .commits
                .and_then(|c| c.nodes.into_iter().next())
                .and_then(|node| node.commit.rollup)
                .map(|rollup| rollup.contexts);
            result
                .checks
                .extend(checks.read(contexts)?.into_iter().map(Check::from));
        }
        result.last_review = last_review(&items);
        result.events = items.into_iter().filter_map(Item::event).collect();
        Ok(result)
    }

    pub async fn set_viewed(
        &self,
        target: &PullTarget,
        head: &Oid,
        path: &RelativePath,
        action: ViewAction,
    ) -> AppResult<ViewResult> {
        #[derive(Serialize)]
        struct Pull<'a> {
            owner: &'a str,
            repo: &'a str,
            number: u32,
        }
        #[derive(Deserialize)]
        struct Lookup {
            repository: Repo,
        }
        #[derive(Deserialize)]
        struct Repo {
            pull: Id,
        }
        #[derive(Deserialize)]
        struct Id {
            id: String,
            head: Oid,
        }
        #[derive(Serialize)]
        struct Mark<'a> {
            id: String,
            path: &'a RelativePath,
        }
        #[derive(Deserialize)]
        struct Change {
            change: Payload,
        }
        #[derive(Deserialize)]
        struct Payload {
            pull: Head,
        }
        #[derive(Deserialize)]
        struct Head {
            head: Oid,
        }
        let lookup:Lookup=self.graphql("query ViewedPull($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){pull:pullRequest(number:$number){id head:headRefOid}}}",Pull { owner:target.repository.owner(),repo:target.repository.name(),number:target.number.as_u32() }).await?;
        if lookup.repository.pull.head != *head {
            return Err(AppError::conflict(
                "This PR changed. Refresh before marking files reviewed.",
            ));
        }
        let mutation = match action {
            ViewAction::View => {
                "mutation View($id:ID!,$path:String!){change:markFileAsViewed(input:{pullRequestId:$id,path:$path}){pull:pullRequest{head:headRefOid}}}"
            }
            ViewAction::Unview => {
                "mutation Unview($id:ID!,$path:String!){change:unmarkFileAsViewed(input:{pullRequestId:$id,path:$path}){pull:pullRequest{head:headRefOid}}}"
            }
        };
        let response: Change = self
            .graphql(
                mutation,
                Mark {
                    id: lookup.repository.pull.id,
                    path,
                },
            )
            .await?;
        if response.change.pull.head != *head {
            return Err(AppError::conflict(
                "The PR changed while saving your progress. Refresh to check the file.",
            ));
        }
        Ok(ViewResult {
            viewed: action == ViewAction::View,
        })
    }
}

fn last_review(items: &[Item]) -> Option<Oid> {
    items
        .iter()
        .filter_map(|item| match item {
            Item::PullRequestReview {
                viewer_did_author: true,
                submitted_at: Some(at),
                commit: Some(commit),
                state,
                ..
            } if state != "PENDING" => Some((*at, commit.oid.clone())),
            _ => None,
        })
        .max_by_key(|(at, _)| *at)
        .map(|(_, oid)| oid)
}

#[derive(Deserialize, Clone, Copy, PartialEq, Eq)]
pub enum ViewAction {
    View,
    Unview,
}
#[derive(Serialize)]
pub struct ViewResult {
    pub viewed: bool,
}
