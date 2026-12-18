use std::sync::Arc;

use axum::{
    Json, Router,
    extract::{Query, State},
    routing::{get, post},
};
use serde::{Deserialize, Serialize};

use crate::{
    AppState, analysis,
    error::{AppError, AppResult},
    github::{
        Candidates, GitHubTarget, InlineComment, MergeAction, PullStatus, PullTarget,
        ReviewComment, ReviewRequests, ReviewSubmission, ReviewerChange,
        activity::{Activity, ViewAction, ViewResult},
        review_requests::RequestScope,
        reviews::{CommentId, Resolution, ReviewAction, ThreadStatus},
    },
    revision::{Backing, RevisionKey, RevisionSnapshot},
    semantic::{
        definitions::{Found, Lookup, Resolution as Definition, Target},
        highlights,
    },
    source_presentation::FilePresentation,
    types::{NonEmptyText, Oid, PullCommit, RelativePath, ReviewDocument, ReviewSource, Side},
};

pub fn routes() -> Router<Arc<AppState>> {
    Router::new()
        .route("/api/diff", get(get_diff))
        .route("/api/revision", get(get_revision))
        .route("/api/commits", get(get_commits))
        .route("/api/file", get(get_file))
        .route("/api/definition", get(get_definition))
        .route("/api/analysis", get(get_analysis))
        .route("/api/highlights", post(generate_highlights))
        .route("/api/reviews", get(get_reviews))
        .route("/api/activity", get(get_activity))
        .route("/api/reviews/viewed", post(set_viewed))
        .route("/api/reviews/resolution", post(set_resolution))
        .route("/api/review-requests", get(get_review_requests))
        .route("/api/reviews/comment", post(post_comment))
        .route("/api/reviews/reply", post(post_reply))
        .route("/api/reviews/submit", post(post_review))
        .route("/api/pull/status", get(get_pull_status))
        .route("/api/pull/land", post(post_land))
        .route(
            "/api/pull/reviewers",
            get(get_reviewer_candidates).post(post_reviewer_change),
        )
}

#[derive(Deserialize)]
struct ReviewRequestsQuery {
    #[serde(default)]
    scope: RequestScope,
}

async fn get_review_requests(
    State(state): State<Arc<AppState>>,
    Query(query): Query<ReviewRequestsQuery>,
) -> AppResult<Json<ReviewRequests>> {
    state.github.review_requests(query.scope).await.map(Json)
}

impl AppState {
    fn backing(&self, target: &GitHubTarget) -> Backing<'_> {
        Backing {
            local: &self.local,
            github: &self.github,
            pull: target.pull().map(|pull| pull.number),
        }
    }

    async fn revision(
        &self,
        target: &GitHubTarget,
        base_oid: Oid,
        head_oid: Oid,
    ) -> AppResult<Arc<RevisionSnapshot>> {
        let key = RevisionKey {
            repository: target.repository.clone(),
            base_oid,
            head_oid,
        };
        let backing = self.backing(target);
        self.revisions
            .get_or_build(key, |key| crate::revision::load(backing, key))
            .await
    }
}

#[derive(Deserialize)]
struct UrlQuery {
    url: GitHubTarget,
}

async fn get_activity(
    State(state): State<Arc<AppState>>,
    Query(query): Query<RevisionQuery>,
) -> AppResult<Json<Activity>> {
    state
        .github
        .activity(&query.url, query.head_oid)
        .await
        .map(Json)
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ViewBody {
    url: PullTarget,
    head_oid: Oid,
    path: RelativePath,
    action: ViewAction,
}
async fn set_viewed(
    State(state): State<Arc<AppState>>,
    Json(body): Json<ViewBody>,
) -> AppResult<Json<ViewResult>> {
    state
        .github
        .set_viewed(&body.url, &body.head_oid, &body.path, body.action)
        .await
        .map(Json)
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ResolutionBody {
    url: PullTarget,
    root_id: CommentId,
    action: Resolution,
}
async fn set_resolution(
    State(state): State<Arc<AppState>>,
    Json(body): Json<ResolutionBody>,
) -> AppResult<Json<ThreadStatus>> {
    state
        .github
        .set_resolution(&body.url, body.root_id, body.action)
        .await
        .map(Json)
}

#[derive(Deserialize)]
struct PullQuery {
    url: PullTarget,
}

/// Whether the pinned review head is still the pull request's latest head.
#[derive(Serialize)]
#[serde(tag = "_tag", rename_all_fields = "camelCase")]
pub(crate) enum HeadFreshness {
    Current,
    Behind { latest_head_oid: Oid },
}

#[derive(Serialize)]
#[serde(
    tag = "source",
    rename_all = "lowercase",
    rename_all_fields = "camelCase"
)]
pub(crate) enum RevisionResponse {
    GitHub,
    Local {
        path: String,
        checked_at: u64,
        head: HeadFreshness,
    },
}

#[derive(Serialize)]
pub(crate) struct CommitsResponse {
    pub(crate) commits: Vec<PullCommit>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FullFileResponse {
    old_text: String,
    new_text: String,
    presentation: FilePresentation,
}

#[derive(Serialize)]
pub(crate) struct CommentsResponse {
    pub(crate) comments: Vec<ReviewComment>,
}

#[derive(Serialize)]
struct CommentResponse {
    comment: ReviewComment,
}

#[derive(Serialize)]
struct SubmitReviewResponse {
    event: ReviewAction,
}

async fn get_diff(
    State(state): State<Arc<AppState>>,
    Query(query): Query<UrlQuery>,
) -> AppResult<Json<ReviewDocument>> {
    let target = query.url;
    let metadata = state.github.metadata(&target).await?;
    let snapshot = state
        .revision(
            &target,
            metadata.revision.base_oid.clone(),
            metadata.revision.head_oid.clone(),
        )
        .await?;
    // Resolved per request: a clone made after this revision was first cached
    // backs it from now on.
    let source = state
        .local
        .materialize(
            &target.repository,
            &metadata.revision.base_oid,
            &metadata.revision.head_oid,
            target.pull().map(|pull| pull.number),
        )
        .await?
        .map_or(ReviewSource::GitHub, |repository| ReviewSource::Local {
            path: repository.path.to_string_lossy().into_owned(),
        });
    Ok(Json(ReviewDocument {
        title: metadata.title,
        description_html: metadata.description_html,
        author: metadata.author,
        base: metadata.base,
        head: metadata.head,
        files: Arc::clone(&snapshot.files),
        revision: metadata.revision,
        source,
    }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RevisionQuery {
    url: PullTarget,
    head_oid: Oid,
}

async fn get_revision(
    State(state): State<Arc<AppState>>,
    Query(query): Query<RevisionQuery>,
) -> AppResult<Json<RevisionResponse>> {
    let Some(revision) = state.local.revision(&query.url).await? else {
        return Ok(Json(RevisionResponse::GitHub));
    };
    Ok(Json(RevisionResponse::Local {
        path: revision.repository.path.to_string_lossy().into_owned(),
        checked_at: revision.checked_at,
        head: if revision.latest_head_oid == query.head_oid {
            HeadFreshness::Current
        } else {
            HeadFreshness::Behind {
                latest_head_oid: revision.latest_head_oid,
            }
        },
    }))
}

async fn get_commits(
    State(state): State<Arc<AppState>>,
    Query(query): Query<PullQuery>,
) -> AppResult<Json<CommitsResponse>> {
    let target = query.url;
    let metadata = state
        .github
        .metadata(&GitHubTarget::from(target.clone()))
        .await?;
    let commits = match state
        .local
        .load_pull_commits(&target, &metadata.revision)
        .await?
    {
        Some(commits) => commits,
        None => state.github.pull_commits(&target).await?,
    };
    Ok(Json(CommitsResponse { commits }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DefinitionQuery {
    url: GitHubTarget,
    path: RelativePath,
    base_oid: Oid,
    head_oid: Oid,
    side: Side,
    line: std::num::NonZeroUsize,
    column: usize,
}

pub type DefinitionCache =
    crate::cache::SingleFlightCache<(RevisionKey, Side, Lookup), Vec<Target>>;

async fn get_definition(
    State(state): State<Arc<AppState>>,
    Query(query): Query<DefinitionQuery>,
) -> AppResult<Json<Definition>> {
    let snapshot = state
        .revision(&query.url, query.base_oid, query.head_oid)
        .await?;
    let backing = state.backing(&query.url);
    let prepared = snapshot.prepared(backing).await?;
    let side = query.side;
    let found = tokio::task::spawn_blocking(move || {
        prepared.definition(&query.path, side, query.line, query.column)
    })
    .await
    .map_err(|err| AppError::internal(format!("Definition lookup stopped: {err}")))?
    .ok_or_else(|| AppError::not_found("No identifier here."))?;
    match found {
        Found::Here(result) => Ok(Json(result)),
        Found::Elsewhere(lookup) => {
            let snapshot = &snapshot;
            let key = &snapshot.key;
            let Some(repo) = backing
                .local
                .materialize(&key.repository, &key.base_oid, &key.head_oid, backing.pull)
                .await?
            else {
                return Ok(Json(lookup.finish(Vec::new())));
            };
            let oid = match side {
                Side::Old => &key.base_oid,
                Side::New => &key.head_oid,
            };
            let targets = state
                .definitions
                .get_or_build(
                    (key.clone(), side, lookup.clone()),
                    |(_, _, search)| async move {
                        let excluded = snapshot
                            .files
                            .iter()
                            .filter_map(|file| file.path_on(side))
                            .collect();
                        crate::local::definitions::search(&repo, oid, &search, &excluded).await
                    },
                )
                .await?;
            Ok(Json(lookup.finish(targets.as_ref().clone())))
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FileQuery {
    url: GitHubTarget,
    path: RelativePath,
    base_oid: Oid,
    head_oid: Oid,
}

async fn get_file(
    State(state): State<Arc<AppState>>,
    Query(query): Query<FileQuery>,
) -> AppResult<Json<FullFileResponse>> {
    let snapshot = state
        .revision(&query.url, query.base_oid, query.head_oid)
        .await?;
    let missing = || {
        AppError::not_found(format!(
            "{} was not found in this immutable review.",
            query.path
        ))
    };
    let backing = state.backing(&query.url);
    let pairs = snapshot.file_pairs(backing).await?;
    if pairs.not_text.contains(&query.path) {
        return Err(AppError::bad_request(format!(
            "{} is not UTF-8 text.",
            query.path
        )));
    }
    let pair = pairs
        .text
        .iter()
        .find(|pair| pair.path == query.path)
        .ok_or_else(missing)?;
    let presentation = snapshot
        .prepared(backing)
        .await?
        .file_presentation(&query.path)
        .ok_or_else(missing)?;
    Ok(Json(FullFileResponse {
        old_text: pair.old_text.clone(),
        new_text: pair.new_text.clone(),
        presentation,
    }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AnalysisQuery {
    url: GitHubTarget,
    base_oid: Oid,
    head_oid: Oid,
    whitespace: analysis::WhitespaceMode,
    semantic: analysis::Toggle,
    test_hunks: analysis::Toggle,
    import_hunks: analysis::Toggle,
    formatting: analysis::Toggle,
    move_hunks: analysis::Toggle,
    syntax: analysis::Toggle,
    inline_diff: analysis::InlineDiff,
}

async fn get_analysis(
    State(state): State<Arc<AppState>>,
    Query(query): Query<AnalysisQuery>,
) -> AppResult<Json<Arc<analysis::AnalysisSnapshot>>> {
    let snapshot = state
        .revision(&query.url, query.base_oid.clone(), query.head_oid.clone())
        .await?;
    analyze(&state, &query, snapshot).await.map(Json)
}

#[derive(Deserialize)]
struct HighlightRequest {
    model: highlights::Model,
}

async fn generate_highlights(
    State(state): State<Arc<AppState>>,
    Query(query): Query<AnalysisQuery>,
    Json(request): Json<HighlightRequest>,
) -> AppResult<Json<highlights::Highlights>> {
    let settings = state.settings.load().await?.settings;
    if settings.highlight_model != Some(request.model)
        || !settings.diff.semantic
        || query.semantic != analysis::Toggle::Enabled
    {
        return Err(AppError::conflict(
            "Enable semantic analysis and save the selected local model in Settings.",
        ));
    }
    let snapshot = state
        .revision(&query.url, query.base_oid.clone(), query.head_oid.clone())
        .await?;
    let analysis = analyze(&state, &query, Arc::clone(&snapshot)).await?;
    let prepared = snapshot.prepared(state.backing(&query.url)).await?;
    highlights::generate(
        &prepared,
        &analysis.navigation,
        &snapshot.files,
        request.model,
    )
    .await
    .map(Json)
}

async fn analyze(
    state: &AppState,
    query: &AnalysisQuery,
    snapshot: Arc<RevisionSnapshot>,
) -> AppResult<Arc<analysis::AnalysisSnapshot>> {
    let key = analysis::AnalysisSnapshotKey {
        revision: snapshot.key.clone(),
        options: analysis::AnalysisOptions {
            whitespace: query.whitespace,
            semantic: query.semantic,
            test_hunks: query.test_hunks,
            import_hunks: query.import_hunks,
            formatting: query.formatting,
            move_hunks: query.move_hunks,
            syntax: query.syntax,
            inline_diff: query.inline_diff,
        },
    };
    state
        .analysis
        .get_or_build(key, |key| {
            analysis::build(state.backing(&query.url), snapshot, key.options)
        })
        .await
}

async fn get_reviews(
    State(state): State<Arc<AppState>>,
    Query(query): Query<PullQuery>,
) -> AppResult<Json<CommentsResponse>> {
    Ok(Json(CommentsResponse {
        comments: state.github.review_comments(&query.url).await?,
    }))
}

async fn post_comment(
    State(state): State<Arc<AppState>>,
    Json(comment): Json<InlineComment>,
) -> AppResult<Json<CommentResponse>> {
    Ok(Json(CommentResponse {
        comment: state.github.create_comment(&comment).await?,
    }))
}

async fn get_pull_status(
    State(state): State<Arc<AppState>>,
    Query(query): Query<PullQuery>,
) -> AppResult<Json<PullStatus>> {
    Ok(Json(state.github.pull_status(&query.url).await?))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LandBody {
    url: PullTarget,
    /// The head the reviewer read; GitHub refuses to land a branch that moved since.
    head_oid: Oid,
    action: MergeAction,
}

async fn post_land(
    State(state): State<Arc<AppState>>,
    Json(body): Json<LandBody>,
) -> AppResult<Json<PullStatus>> {
    Ok(Json(
        state
            .github
            .land(&body.url, &body.head_oid, body.action)
            .await?,
    ))
}

#[derive(Deserialize)]
struct CandidatesQuery {
    url: PullTarget,
    #[serde(default)]
    query: String,
}

async fn get_reviewer_candidates(
    State(state): State<Arc<AppState>>,
    Query(query): Query<CandidatesQuery>,
) -> AppResult<Json<Candidates>> {
    Ok(Json(
        state
            .github
            .reviewer_candidates(&query.url, &query.query)
            .await?,
    ))
}

#[derive(Deserialize)]
struct ReviewerChangeBody {
    url: PullTarget,
    change: ReviewerChange,
}

async fn post_reviewer_change(
    State(state): State<Arc<AppState>>,
    Json(body): Json<ReviewerChangeBody>,
) -> AppResult<Json<PullStatus>> {
    Ok(Json(
        state
            .github
            .change_reviewers(&body.url, body.change)
            .await?,
    ))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ReplyBody {
    url: PullTarget,
    comment_id: CommentId,
    body: NonEmptyText,
}

async fn post_reply(
    State(state): State<Arc<AppState>>,
    Json(body): Json<ReplyBody>,
) -> AppResult<Json<CommentResponse>> {
    Ok(Json(CommentResponse {
        comment: state
            .github
            .reply(&body.url, body.comment_id, &body.body)
            .await?,
    }))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SubmitBody {
    url: PullTarget,
    commit_id: Oid,
    body: String,
    event: ReviewAction,
}

async fn post_review(
    State(state): State<Arc<AppState>>,
    Json(body): Json<SubmitBody>,
) -> AppResult<Json<SubmitReviewResponse>> {
    let submission = ReviewSubmission::new(body.event, &body.body)?;
    state
        .github
        .submit_review(&body.url, &body.commit_id, &submission)
        .await?;
    Ok(Json(SubmitReviewResponse {
        event: submission.action(),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn revision_response_keeps_the_elm_contract_typed() {
        let response = RevisionResponse::Local {
            path: "/tmp/acme/demo".to_owned(),
            checked_at: 42,
            head: HeadFreshness::Behind {
                latest_head_oid: Oid::parse("2".repeat(40)).unwrap(),
            },
        };
        assert_eq!(
            serde_json::to_value(response).unwrap(),
            serde_json::json!({
                "source": "local",
                "path": "/tmp/acme/demo",
                "checkedAt": 42,
                "head": { "_tag": "Behind", "latestHeadOid": "2".repeat(40) }
            })
        );
    }
}
