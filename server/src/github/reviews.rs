use std::collections::HashMap;

use futures::{TryStreamExt, stream};
use serde::{Deserialize, Serialize};

use crate::{
    error::{AppError, AppResult},
    types::{LineNumber, NonEmptyText, Oid, RelativePath, Timestamp},
};

use super::{GitHub, PullTarget, review_requests::Account};

const COMMENT_PAGE_SIZE: usize = 100;
const MAX_COMMENT_PAGES: usize = 30;

const REVIEW_THREADS_QUERY: &str = "query HunkerReviewThreads($owner: String!, $repo: String!, $number: Int!, $cursor: String) { viewer { login } repository(owner: $owner, name: $repo) { pullRequest(number: $number) { reviewThreads(first: 100, after: $cursor) { nodes { id isResolved viewerCanResolve viewerCanUnresolve comments(first: 1) { nodes { fullDatabaseId } } } pageInfo { hasNextPage endCursor } } } } }";

impl GitHub {
    pub async fn review_comments(&self, target: &PullTarget) -> AppResult<Vec<ReviewComment>> {
        let (values, threads) = futures::try_join!(
            self.paged::<ReviewCommentResponse>(
                super::transport::FULL,
                |page| {
                    format!(
                        "https://api.github.com/repos/{}/pulls/{}/comments?per_page={COMMENT_PAGE_SIZE}&page={page}",
                        target.repository, target.number
                    )
                },
                COMMENT_PAGE_SIZE,
                MAX_COMMENT_PAGES,
            ),
            self.resolutions(target),
        )?;
        Ok(values
            .into_iter()
            .map(|value| ReviewComment::new(value, CommentSource::Existing(&threads)))
            .collect())
    }

    async fn resolutions(&self, target: &PullTarget) -> AppResult<ReviewThreads> {
        let (viewer, first) = self.thread_page(target, None).await?;
        let pages = stream::try_unfold(first, |page| async move {
            let Some(threads) = page else {
                return Ok::<_, AppError>(None);
            };
            let next = match (
                threads.page_info.has_next_page,
                threads.page_info.end_cursor,
            ) {
                (true, Some(cursor)) => self.thread_page(target, Some(&cursor)).await?.1,
                (true, None) => {
                    return Err(AppError::upstream("GitHub omitted the next thread cursor."));
                }
                (false, _) => None,
            };
            Ok(Some((threads.nodes, next)))
        })
        .try_collect::<Vec<_>>()
        .await?;
        let by_root = pages
            .into_iter()
            .flatten()
            .filter_map(|thread| {
                let root = thread
                    .comments
                    .nodes
                    .first()?
                    .full_database_id
                    .as_ref()?
                    .id()?;
                Some((root, thread))
            })
            .collect();
        Ok(ReviewThreads { viewer, by_root })
    }

    /// The viewer is available even when GitHub no longer exposes the PR's threads.
    async fn thread_page(
        &self,
        target: &PullTarget,
        cursor: Option<&str>,
    ) -> AppResult<(Account, Option<Threads>)> {
        let body = GraphQlRequest {
            query: REVIEW_THREADS_QUERY,
            variables: ThreadVariables {
                owner: target.repository.owner(),
                repo: target.repository.name(),
                number: target.number.as_u32(),
                cursor,
            },
        };
        let page: ThreadsResponse = self
            .post("https://api.github.com/graphql", "application/json", &body)
            .await?
            .json()
            .await
            .map_err(|_| AppError::upstream("GitHub returned malformed review thread data."))?;
        Ok((
            page.data.viewer,
            page.data
                .repository
                .and_then(|repository| repository.pull_request)
                .map(|pull| pull.review_threads),
        ))
    }

    pub async fn set_resolution(
        &self,
        target: &PullTarget,
        root: CommentId,
        action: Resolution,
    ) -> AppResult<ThreadStatus> {
        #[derive(Serialize)]
        struct Variables<'a> {
            id: &'a str,
        }
        #[derive(Deserialize)]
        struct ResultData {
            change: Changed,
        }
        #[derive(Deserialize)]
        struct Changed {
            thread: ThreadStatus,
        }
        // REST comment IDs are stable across refreshes. Resolve the GraphQL
        // node on this PR, so a stale or foreign id cannot change a thread.
        let threads = self.resolutions(target).await?;
        let thread = threads
            .by_root
            .get(&root)
            .ok_or_else(|| AppError::conflict("This thread is no longer on the pull request."))?;
        if thread.is_resolved == (action == Resolution::Resolve) {
            return Ok(ThreadStatus {
                resolved: thread.is_resolved,
            });
        }
        let (allowed, mutation) = match action {
            Resolution::Resolve => (
                thread.viewer_can_resolve,
                "mutation Resolve($id: ID!){ change: resolveReviewThread(input:{threadId:$id}){ thread{ resolved:isResolved } } }",
            ),
            Resolution::Reopen => (
                thread.viewer_can_unresolve,
                "mutation Reopen($id: ID!){ change: unresolveReviewThread(input:{threadId:$id}){ thread{ resolved:isResolved } } }",
            ),
        };
        if !allowed {
            return Err(AppError::conflict(
                "You cannot change this conversation on GitHub.",
            ));
        }
        let result: ResultData = self.graphql(mutation, Variables { id: &thread.id }).await?;
        Ok(result.change.thread)
    }

    pub async fn reply(
        &self,
        target: &PullTarget,
        comment_id: CommentId,
        body: &NonEmptyText,
    ) -> AppResult<ReviewComment> {
        let value: ReviewCommentResponse = self
            .post_comment(
                &format!(
                    "https://api.github.com/repos/{}/pulls/{}/comments/{}/replies",
                    target.repository, target.number, comment_id.0
                ),
                &ReplyPayload {
                    body: body.as_str(),
                },
            )
            .await?;
        Ok(ReviewComment::new(value, CommentSource::Posted))
    }

    pub async fn create_comment(&self, comment: &InlineComment) -> AppResult<ReviewComment> {
        let target = &comment.pull_url;
        self.require_head(target, &comment.commit_id).await?;
        let value: ReviewCommentResponse = self
            .post_comment(
                &format!(
                    "https://api.github.com/repos/{}/pulls/{}/comments",
                    target.repository, target.number
                ),
                &InlineCommentPayload {
                    body: comment.body.as_str(),
                    commit_id: &comment.commit_id,
                    path: &comment.path,
                    range: comment.range,
                },
            )
            .await?;
        Ok(ReviewComment::new(value, CommentSource::Posted))
    }

    pub(super) async fn require_head(&self, target: &PullTarget, expected: &Oid) -> AppResult<()> {
        #[derive(Deserialize)]
        struct PullHead {
            head: Head,
        }
        #[derive(Deserialize)]
        struct Head {
            sha: Oid,
        }
        let current: PullHead = self
            .json(&super::GitHubTarget::from(target.clone()).api_url())
            .await?;
        if &current.head.sha != expected {
            return Err(AppError::conflict(
                "This pull request has new commits. Refresh and review the new changes first.",
            ));
        }
        Ok(())
    }

    // The head may advance between the check and the POST. Always send the
    // exact reviewed commit as well, so GitHub cannot apply it to a later one.
    pub async fn submit_review(
        &self,
        target: &PullTarget,
        head: &Oid,
        submission: &ReviewSubmission,
    ) -> AppResult<()> {
        self.require_head(target, head).await?;
        self.post(
            &format!(
                "https://api.github.com/repos/{}/pulls/{}/reviews",
                target.repository, target.number
            ),
            "application/vnd.github+json",
            &SubmitReviewPayload {
                commit_id: head,
                body: submission.body().map(NonEmptyText::as_str),
                event: submission.action(),
            },
        )
        .await?;
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct CommentId(u64);

/// A submitted (or pending) review, which groups the inline comments it posted.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ReviewId(u64);

impl ReviewId {
    /// GraphQL sends a review's `fullDatabaseId` as a `BigInt` string; review
    /// IDs already exceed GraphQL's 32-bit `databaseId`.
    pub fn parse(value: &str) -> Option<Self> {
        value.parse().ok().map(Self)
    }
}

#[derive(Serialize, Deserialize)]
pub struct ThreadStatus {
    pub resolved: bool,
}

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
pub enum Resolution {
    Resolve,
    Reopen,
}

#[derive(Serialize)]
struct ReplyPayload<'a> {
    body: &'a str,
}

#[derive(Serialize)]
struct InlineCommentPayload<'a> {
    body: &'a str,
    commit_id: &'a Oid,
    path: &'a RelativePath,
    #[serde(flatten)]
    range: CommentRange,
}

#[derive(Serialize)]
struct SubmitReviewPayload<'a> {
    commit_id: &'a Oid,
    #[serde(skip_serializing_if = "Option::is_none")]
    body: Option<&'a str>,
    event: ReviewAction,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ReviewAction {
    Comment,
    Approve,
    RequestChanges,
}

/// A review GitHub will accept: only approvals may omit the summary.
#[derive(Debug, Clone)]
pub enum ReviewSubmission {
    Approve(Option<NonEmptyText>),
    Comment(NonEmptyText),
    RequestChanges(NonEmptyText),
}

impl ReviewSubmission {
    pub fn new(action: ReviewAction, body: &str) -> AppResult<Self> {
        let summary = NonEmptyText::parse(body).ok();
        match (action, summary) {
            (ReviewAction::Approve, summary) => Ok(Self::Approve(summary)),
            (ReviewAction::Comment, Some(summary)) => Ok(Self::Comment(summary)),
            (ReviewAction::RequestChanges, Some(summary)) => Ok(Self::RequestChanges(summary)),
            (ReviewAction::Comment | ReviewAction::RequestChanges, None) => Err(
                AppError::bad_request("Comment and request-changes reviews require a summary."),
            ),
        }
    }

    pub fn action(&self) -> ReviewAction {
        match self {
            Self::Approve(_) => ReviewAction::Approve,
            Self::Comment(_) => ReviewAction::Comment,
            Self::RequestChanges(_) => ReviewAction::RequestChanges,
        }
    }

    fn body(&self) -> Option<&NonEmptyText> {
        match self {
            Self::Approve(summary) => summary.as_ref(),
            Self::Comment(summary) | Self::RequestChanges(summary) => Some(summary),
        }
    }
}

#[derive(Serialize)]
struct GraphQlRequest<'a> {
    query: &'static str,
    variables: ThreadVariables<'a>,
}

#[derive(Serialize)]
struct ThreadVariables<'a> {
    owner: &'a str,
    repo: &'a str,
    number: u32,
    cursor: Option<&'a str>,
}

#[derive(Deserialize)]
struct ReviewCommentResponse {
    id: CommentId,
    path: String,
    body_text: String,
    body_html: String,
    user: Option<CommentUser>,
    html_url: String,
    created_at: Timestamp,
    in_reply_to_id: Option<CommentId>,
    pull_request_review_id: Option<ReviewId>,
    diff_hunk: Option<String>,
    line: Option<usize>,
    original_line: Option<usize>,
    side: Option<CommentSide>,
    original_side: Option<CommentSide>,
    start_line: Option<usize>,
    original_start_line: Option<usize>,
    start_side: Option<CommentSide>,
}

#[derive(Deserialize)]
struct CommentUser {
    login: String,
    avatar_url: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewComment {
    pub id: CommentId,
    pub root_id: CommentId,
    /// The review that posted this comment; replies usually get their own.
    pub review_id: Option<ReviewId>,
    pub path: String,
    /// The patch lines GitHub shows above the comment, ending at its line.
    pub diff_hunk: Option<String>,
    pub body_text: String,
    pub body_html: String,
    pub author: String,
    pub avatar_url: Option<String>,
    pub html_url: String,
    pub created_at: Timestamp,
    pub anchor: CommentAnchor,
    pub resolved: bool,
    pub viewer_did_author: bool,
}

/// Where a review comment sits. GitHub keeps a comment's original position
/// once later commits move its line out of the diff, and file-level comments
/// have no line at all.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub enum CommentAnchor {
    Current {
        line: usize,
        side: CommentSide,
    },
    CurrentRange {
        start_line: usize,
        start_side: CommentSide,
        line: usize,
        side: CommentSide,
    },
    OutdatedRange {
        start_line: usize,
        start_side: CommentSide,
        line: usize,
        side: CommentSide,
    },
    Outdated {
        original_line: usize,
        original_side: CommentSide,
    },
    File,
}

impl CommentAnchor {
    fn new(
        line: Option<usize>,
        side: Option<CommentSide>,
        original_line: Option<usize>,
        original_side: Option<CommentSide>,
        start: Option<(usize, CommentSide)>,
        original_start: Option<(usize, CommentSide)>,
    ) -> Self {
        match (line.zip(side), original_line.zip(original_side)) {
            (Some((line, side)), _) => match start {
                Some((start_line, start_side)) => Self::CurrentRange {
                    start_line,
                    start_side,
                    line,
                    side,
                },
                None => Self::Current { line, side },
            },
            (None, Some((line, side))) => match original_start {
                Some((start_line, start_side)) => Self::OutdatedRange {
                    start_line,
                    start_side,
                    line,
                    side,
                },
                None => Self::Outdated {
                    original_line: line,
                    original_side: side,
                },
            },
            (None, None) => Self::File,
        }
    }
}

struct ReviewThreads {
    viewer: Account,
    by_root: HashMap<CommentId, Thread>,
}

#[derive(Clone, Copy)]
enum CommentSource<'a> {
    Posted,
    Existing(&'a ReviewThreads),
}

impl ReviewComment {
    fn new(value: ReviewCommentResponse, source: CommentSource<'_>) -> Self {
        let root_id = value.in_reply_to_id.unwrap_or(value.id);
        let (resolved, viewer_did_author) = match source {
            CommentSource::Posted => (false, true),
            CommentSource::Existing(threads) => (
                threads
                    .by_root
                    .get(&root_id)
                    .is_some_and(|thread| thread.is_resolved),
                value
                    .user
                    .as_ref()
                    .is_some_and(|user| user.login.eq_ignore_ascii_case(&threads.viewer.login)),
            ),
        };
        let (author, avatar_url) = match value.user {
            Some(user) => (user.login, user.avatar_url),
            None => ("GitHub user".to_owned(), None),
        };
        Self {
            id: value.id,
            root_id,
            review_id: value.pull_request_review_id,
            path: value.path,
            diff_hunk: value.diff_hunk.filter(|hunk| !hunk.trim().is_empty()),
            body_text: value.body_text,
            body_html: value.body_html,
            author,
            avatar_url,
            html_url: value.html_url,
            created_at: value.created_at,
            anchor: CommentAnchor::new(
                value.line,
                value.side,
                value.original_line,
                value.original_side.or(value.side),
                value.start_line.zip(value.start_side),
                value.original_start_line.zip(value.start_side),
            ),
            resolved,
            viewer_did_author,
        }
    }
}

/// An inline comment request, decoded into GitHub-valid anchors at the HTTP
/// boundary.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InlineComment {
    pub pull_url: PullTarget,
    pub commit_id: Oid,
    pub path: RelativePath,
    #[serde(flatten)]
    range: CommentRange,
    pub body: NonEmptyText,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RangeInput {
    line: LineNumber,
    side: CommentSide,
    start_line: Option<LineNumber>,
    start_side: Option<CommentSide>,
}

#[derive(Debug, Clone, Copy, Deserialize, Serialize)]
#[serde(try_from = "RangeInput", untagged)]
enum CommentRange {
    Single {
        line: LineNumber,
        side: CommentSide,
    },
    Multiple {
        start_line: LineNumber,
        start_side: CommentSide,
        line: LineNumber,
        side: CommentSide,
    },
}

impl TryFrom<RangeInput> for CommentRange {
    type Error = &'static str;

    fn try_from(input: RangeInput) -> Result<Self, Self::Error> {
        let RangeInput {
            line,
            side,
            start_line,
            start_side,
        } = input;
        match (start_line, start_side) {
            (None, None) => Ok(Self::Single { line, side }),
            // Opposite sides have independent line numbers. Only patch order
            // (resolved by the reviewer) tells us which comes first.
            (Some(start_line), Some(start_side)) if start_side == side && start_line >= line => {
                Err("The comment must end after its first line.")
            }
            (Some(start_line), Some(start_side)) => Ok(Self::Multiple {
                start_line,
                start_side,
                line,
                side,
            }),
            (Some(_), None) | (None, Some(_)) => Err("Provide both startLine and startSide."),
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "UPPERCASE")]
pub enum CommentSide {
    Left,
    Right,
}

#[derive(Deserialize)]
struct ThreadsResponse {
    data: ThreadsData,
}

#[derive(Deserialize)]
struct ThreadsData {
    viewer: Account,
    repository: Option<ThreadsRepository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ThreadsRepository {
    pull_request: Option<ThreadsPull>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ThreadsPull {
    review_threads: Threads,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Threads {
    nodes: Vec<Thread>,
    page_info: PageInfo,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Thread {
    id: String,
    viewer_can_resolve: bool,
    viewer_can_unresolve: bool,
    is_resolved: bool,
    comments: ThreadComments,
}

#[derive(Deserialize)]
struct ThreadComments {
    nodes: Vec<ThreadComment>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ThreadComment {
    full_database_id: Option<DatabaseId>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum DatabaseId {
    Number(u64),
    Text(String),
}

impl DatabaseId {
    fn id(&self) -> Option<CommentId> {
        match self {
            Self::Number(value) => Some(CommentId(*value)),
            Self::Text(value) => value.parse().ok().map(CommentId),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PageInfo {
    has_next_page: bool,
    end_cursor: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mine_uses_the_viewer_for_loaded_comments_and_includes_new_posts() {
        let threads = ReviewThreads {
            viewer: Account {
                login: "Reviewer".to_owned(),
            },
            by_root: HashMap::new(),
        };
        let comment = |login: Option<&str>| {
            serde_json::from_value(serde_json::json!({
                "id": 11, "in_reply_to_id": 10, "path": "src/main.rs",
                "body_text": "Agreed", "body_html": "<p>Agreed</p>",
                "html_url": "https://github.com/example/repo/pull/1#discussion_r11",
                "created_at": "2026-08-10T12:00:00Z",
                "user": login.map(|login| serde_json::json!({ "login": login })),
            }))
            .unwrap()
        };
        let mine = |login| {
            ReviewComment::new(comment(login), CommentSource::Existing(&threads)).viewer_did_author
        };
        assert!(mine(Some("reviewer")));
        assert!(!mine(Some("author")));
        assert!(!mine(None));
        assert!(
            ReviewComment::new(comment(Some("reviewer")), CommentSource::Posted).viewer_did_author
        );
    }

    #[test]
    fn every_review_action_is_pinned() {
        let head = Oid::parse("a".repeat(40)).unwrap();
        for event in [
            ReviewAction::Approve,
            ReviewAction::Comment,
            ReviewAction::RequestChanges,
        ] {
            let payload = SubmitReviewPayload {
                commit_id: &head,
                body: None,
                event,
            };
            assert_eq!(
                serde_json::to_value(payload).unwrap()["commit_id"],
                head.as_str()
            );
        }
    }

    #[test]
    fn review_actions_decode_once_as_a_closed_type() {
        assert_eq!(
            serde_json::from_str::<ReviewAction>("\"APPROVE\"").unwrap(),
            ReviewAction::Approve
        );
        assert!(serde_json::from_str::<ReviewAction>("\"MERGE\"").is_err());
    }

    #[test]
    fn inline_payload_excludes_the_hunker_route_field() {
        let commit_id = Oid::parse("a".repeat(40)).unwrap();
        let path = RelativePath::parse("src/main.rs").unwrap();
        let payload = InlineCommentPayload {
            body: "Please rename this.",
            commit_id: &commit_id,
            path: &path,
            range: CommentRange::Single {
                line: serde_json::from_str("12").unwrap(),
                side: CommentSide::Right,
            },
        };
        assert_eq!(
            serde_json::to_value(&payload).unwrap(),
            serde_json::json!({
                "body": "Please rename this.",
                "commit_id": "a".repeat(40),
                "path": "src/main.rs",
                "line": 12,
                "side": "RIGHT"
            })
        );
    }

    #[test]
    fn multi_line_comments_send_both_endpoints_and_reject_incomplete_ranges() {
        let request = serde_json::json!({
            "pullUrl":"https://github.com/example/hunker/pull/42",
            "commitId":"a".repeat(40), "path":"src/main.rs", "body":"Rename.",
            "startLine":15, "startSide":"LEFT", "line":12, "side":"RIGHT"
        });
        let comment: InlineComment = serde_json::from_value(request).unwrap();
        let payload = InlineCommentPayload {
            body: comment.body.as_str(),
            commit_id: &comment.commit_id,
            path: &comment.path,
            range: comment.range,
        };
        assert_eq!(
            serde_json::to_value(payload).unwrap(),
            serde_json::json!({
                "commit_id":"a".repeat(40), "path":"src/main.rs", "body":"Rename.",
                "start_line":15, "start_side":"LEFT", "line":12, "side":"RIGHT"
            })
        );
        for invalid in [
            serde_json::json!({"line":3,"side":"LEFT","startLine":1}),
            serde_json::json!({"line":3,"side":"LEFT","startSide":"LEFT"}),
            serde_json::json!({"line":3,"side":"LEFT","startLine":0,"startSide":"LEFT"}),
            serde_json::json!({"line":3,"side":"LEFT","startLine":3,"startSide":"LEFT"}),
            serde_json::json!({"line":3,"side":"LEFT","startLine":4,"startSide":"LEFT"}),
        ] {
            assert!(serde_json::from_value::<CommentRange>(invalid).is_err());
        }
    }

    #[test]
    fn anchors_comments_to_current_outdated_or_file_positions() {
        assert_eq!(
            CommentAnchor::new(
                Some(4),
                Some(CommentSide::Left),
                Some(2),
                Some(CommentSide::Right),
                None,
                None
            ),
            CommentAnchor::Current {
                line: 4,
                side: CommentSide::Left
            }
        );
        assert_eq!(
            CommentAnchor::new(None, None, Some(2), Some(CommentSide::Right), None, None),
            CommentAnchor::Outdated {
                original_line: 2,
                original_side: CommentSide::Right
            }
        );
        assert_eq!(
            CommentAnchor::new(None, None, None, None, None, None),
            CommentAnchor::File
        );
    }

    #[test]
    fn only_approvals_may_omit_a_review_summary() {
        assert!(ReviewSubmission::new(ReviewAction::Approve, "  ").is_ok());
        assert!(ReviewSubmission::new(ReviewAction::Comment, "  ").is_err());
        assert!(matches!(
            ReviewSubmission::new(ReviewAction::RequestChanges, " fix this "),
            Ok(ReviewSubmission::RequestChanges(summary)) if summary.as_str() == "fix this"
        ));
    }
}
