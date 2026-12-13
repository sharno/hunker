//! GitHub's review-requested filter includes team requests and drops completed
//! reviews. Searching as the viewer also covers repositories outside the catalog.

use serde::{Deserialize, Serialize};

use super::{GitHub, PullNumber};
use crate::{
    error::{AppError, AppResult},
    types::{RepositorySlug, Timestamp},
};

const QUERY: &str = r"
query HunkerReviewRequests($filter: String!, $after: String) {
  viewer { login }
  search(type: ISSUE, query: $filter, first: 100, after: $after) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on PullRequest {
        repository { nameWithOwner }
        number title isDraft updatedAt additions deletions
        author { login }
      }
    }
  }
}
";

#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RequestScope {
    #[default]
    All,
    Direct,
    Teams,
}

impl RequestScope {
    // Keep the default identical to GitHub's /pulls/reviews. In particular a
    // team can be asked to review a PR authored by one of its own members.
    fn filter(self) -> String {
        let reviewer = match self {
            Self::All => "review-requested",
            Self::Direct => "user-review-requested",
            Self::Teams => "team-review-requested-user",
        };
        format!("is:pr {reviewer}:@me state:open archived:false sort:updated-desc")
    }
}

#[derive(Serialize)]
struct Variables<'a> {
    filter: &'a str,
    after: Option<String>,
}

#[derive(Deserialize)]
struct SearchResult {
    viewer: Account,
    search: SearchPage,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SearchPage {
    issue_count: usize,
    page_info: Continuation,
    nodes: Vec<RequestedPull>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PageInfo {
    has_next_page: bool,
    end_cursor: Option<String>,
}

#[derive(Deserialize)]
#[serde(try_from = "PageInfo")]
enum Continuation {
    Last,
    More(String),
}

#[derive(Deserialize, Serialize)]
pub struct Account {
    pub login: String,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Repository {
    pub name_with_owner: RepositorySlug,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RequestedPull {
    pub repository: Repository,
    pub number: PullNumber,
    pub title: String,
    pub is_draft: bool,
    pub author: Option<Account>,
    pub updated_at: Timestamp,
    pub additions: u32,
    pub deletions: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewRequests {
    pub viewer: String,
    pub total: usize,
    pub pull_requests: Vec<RequestedPull>,
}

impl TryFrom<PageInfo> for Continuation {
    type Error = AppError;

    fn try_from(info: PageInfo) -> AppResult<Self> {
        match (info.has_next_page, info.end_cursor) {
            (false, _) => Ok(Self::Last),
            (true, Some(cursor)) => Ok(Self::More(cursor)),
            (true, None) => Err(AppError::upstream(
                "GitHub omitted the next review requests cursor.",
            )),
        }
    }
}

impl GitHub {
    pub async fn review_requests(&self, scope: RequestScope) -> AppResult<ReviewRequests> {
        let filter = scope.filter();
        let SearchResult { viewer, search } = self
            .graphql(
                QUERY,
                Variables {
                    filter: &filter,
                    after: None,
                },
            )
            .await?;
        let mut pull_requests = search.nodes;
        let mut page_info = search.page_info;
        // Search exposes at most 1,000 matches. Keep the total so the UI can
        // tell the viewer when the list is incomplete.
        for _ in 1..10 {
            let Continuation::More(cursor) = page_info else {
                break;
            };
            let SearchResult { search, .. } = self
                .graphql(
                    QUERY,
                    Variables {
                        filter: &filter,
                        after: Some(cursor),
                    },
                )
                .await?;
            pull_requests.extend(search.nodes);
            page_info = search.page_info;
        }
        Ok(ReviewRequests {
            viewer: viewer.login,
            total: search.issue_count,
            pull_requests,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn searches_match_github_review_request_scopes() {
        assert_eq!(
            RequestScope::default().filter(),
            "is:pr review-requested:@me state:open archived:false sort:updated-desc"
        );
        assert_eq!(
            RequestScope::Teams.filter(),
            "is:pr team-review-requested-user:@me state:open archived:false sort:updated-desc"
        );
        assert_eq!(
            RequestScope::Direct.filter(),
            "is:pr user-review-requested:@me state:open archived:false sort:updated-desc"
        );
    }

    #[test]
    fn only_follows_a_cursor_when_github_has_more_results() {
        let next = |has_next_page, end_cursor| {
            Continuation::try_from(PageInfo {
                has_next_page,
                end_cursor,
            })
        };
        assert!(matches!(
            next(false, Some("end".into())),
            Ok(Continuation::Last)
        ));
        assert!(matches!(next(false, None), Ok(Continuation::Last)));
        assert!(
            matches!(next(true, Some("next".into())), Ok(Continuation::More(cursor)) if cursor == "next")
        );
        assert!(next(true, None).is_err());
    }

    #[test]
    fn decodes_search_hits_with_deleted_authors() {
        let result: SearchResult = serde_json::from_str(
            r#"{
            "viewer":{"login":"viewer"},
            "search":{"issueCount":1,"pageInfo":{"hasNextPage":false,"endCursor":"last"},
                "nodes":[{"repository":{"nameWithOwner":"acme/demo"},"number":5,"title":"Fix",
                "isDraft":true,"author":null,"updatedAt":"2026-10-28T14:30:25Z","additions":4,"deletions":2}]}
        }"#,
        )
        .unwrap();
        let [pull] = result.search.nodes.as_slice() else {
            panic!("expected one pull request")
        };
        assert_eq!(pull.repository.name_with_owner.to_string(), "acme/demo");
        assert_eq!(pull.number.as_u32(), 5);
        assert!(pull.is_draft);
        assert!(pull.author.is_none());
    }
}
