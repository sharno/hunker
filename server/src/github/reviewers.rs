//! Asking people and teams to review a pull request: who can be asked,
//! requesting a review (again), and withdrawing a request. Every change
//! answers with the pull request's status read afterwards.

use std::{collections::HashSet, fmt};

use serde::{Deserialize, Serialize};

use crate::error::{AppError, AppResult};

use super::{GitHub, PullStatus, PullTarget};

/// Candidates a search shows of each kind.
const SEARCH_LIMIT: u32 = 12;

/// With an empty search, `teamsOf` names the viewer, so the picker opens on
/// GitHub's suggestions and the viewer's own teams. A search lists matching
/// assignable people and organization teams instead.
const CANDIDATES_QUERY: &str = "query HunkerReviewerCandidates($owner: String!, $repo: String!, $number: Int!, $query: String!, $searching: Boolean!, $teamsOf: [String!], $limit: Int!) { repository(owner: $owner, name: $repo) { pullRequest(number: $number) { author { login } suggestedReviewers { reviewer { login name } } } assignableUsers(first: $limit, query: $query) @include(if: $searching) { nodes { login name } } } repositoryOwner(login: $owner) { ... on Organization { teams(first: $limit, query: $query, userLogins: $teamsOf) { nodes { combinedSlug name } } } } }";

const VIEWER_QUERY: &str = "query HunkerViewer { viewer { login } }";

const PULL_ID_QUERY: &str = "query HunkerPullId($owner: String!, $repo: String!, $number: Int!) { repository(owner: $owner, name: $repo) { pullRequest(number: $number) { id } } }";

/// `union` adds to the requested set; asking someone who already reviewed
/// requests their review again.
const REQUEST_MUTATION: &str = "mutation HunkerRequestReviews($id: ID!, $users: [String!], $teams: [String!]) { requestReviewsByLogin(input: { pullRequestId: $id, userLogins: $users, teamSlugs: $teams, union: true }) { clientMutationId } }";

/// A team inside its organization, written `org/team` as GitHub's
/// `combinedSlug` and `teamSlugs` do.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct TeamSlug {
    organization: String,
    team: String,
}

impl TryFrom<String> for TeamSlug {
    type Error = String;

    fn try_from(value: String) -> Result<Self, Self::Error> {
        match value.split_once('/') {
            Some((organization, team))
                if !organization.is_empty() && !team.is_empty() && !team.contains('/') =>
            {
                Ok(Self {
                    organization: organization.to_owned(),
                    team: team.to_owned(),
                })
            }
            _ => Err(format!("{value:?} is not an org/team slug")),
        }
    }
}

impl From<TeamSlug> for String {
    fn from(slug: TeamSlug) -> Self {
        slug.to_string()
    }
}

impl fmt::Display for TeamSlug {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}/{}", self.organization, self.team)
    }
}

/// An account GitHub can ask for a review. Apps are requested apart from
/// people and never appear here.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(tag = "_tag")]
pub enum Requestable {
    User { login: String },
    Team { slug: TeamSlug },
}

/// Why a candidate is listed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Source {
    /// GitHub suggests them from the changed files' history.
    Suggested,
    YourTeam,
    Match,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Candidate {
    pub reviewer: Requestable,
    /// A person's full name or a team's display name, when it says more
    /// than the login.
    pub title: Option<String>,
    pub source: Source,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Candidates {
    pub candidates: Vec<Candidate>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(tag = "_tag")]
pub enum ReviewerChange {
    /// Requests a review, or requests it again from someone who reviewed.
    Request {
        reviewer: Requestable,
    },
    Withdraw {
        reviewer: Requestable,
    },
}

impl GitHub {
    pub async fn reviewer_candidates(
        &self,
        target: &PullTarget,
        query: &str,
    ) -> AppResult<Candidates> {
        let query = query.trim();
        let (teams_of, team_source) = if query.is_empty() {
            let data: ViewerData = self.graphql(VIEWER_QUERY, NoVariables {}).await?;
            (Some([data.viewer.login]), Source::YourTeam)
        } else {
            (None, Source::Match)
        };
        let data: CandidatesData = self
            .graphql(
                CANDIDATES_QUERY,
                CandidateVariables {
                    owner: target.repository.owner(),
                    repo: target.repository.name(),
                    number: target.number.as_u32(),
                    query,
                    searching: !query.is_empty(),
                    teams_of,
                    limit: SEARCH_LIMIT,
                },
            )
            .await?;
        Ok(candidates(data, team_source))
    }

    pub async fn change_reviewers(
        &self,
        target: &PullTarget,
        change: ReviewerChange,
    ) -> AppResult<PullStatus> {
        match change {
            ReviewerChange::Request { reviewer } => self.request_review(target, reviewer).await,
            ReviewerChange::Withdraw { reviewer } => self.withdraw_request(target, reviewer).await,
        }?;
        self.pull_status(target).await
    }

    async fn request_review(&self, target: &PullTarget, reviewer: Requestable) -> AppResult<()> {
        let data: PullIdData = self
            .graphql(
                PULL_ID_QUERY,
                PullVariables {
                    owner: target.repository.owner(),
                    repo: target.repository.name(),
                    number: target.number.as_u32(),
                },
            )
            .await?;
        let id = data
            .repository
            .and_then(|repository| repository.pull_request)
            .ok_or_else(|| AppError::not_found("GitHub could not find this pull request."))?
            .id;
        let (users, teams) = match reviewer {
            Requestable::User { login } => (vec![login], vec![]),
            Requestable::Team { slug } => (vec![], vec![slug.to_string()]),
        };
        let _: serde::de::IgnoredAny = self
            .graphql(
                REQUEST_MUTATION,
                RequestVariables {
                    id: &id,
                    users,
                    teams,
                },
            )
            .await?;
        Ok(())
    }

    /// GraphQL can only replace the whole requested set, which would race a
    /// concurrent request; REST removes one reviewer.
    async fn withdraw_request(&self, target: &PullTarget, reviewer: Requestable) -> AppResult<()> {
        let body = match reviewer {
            Requestable::User { login } => WithdrawBody {
                reviewers: vec![login],
                team_reviewers: vec![],
            },
            Requestable::Team { slug } => WithdrawBody {
                reviewers: vec![],
                team_reviewers: vec![slug.team],
            },
        };
        self.delete(
            &format!(
                "https://api.github.com/repos/{}/{}/pulls/{}/requested_reviewers",
                target.repository.owner(),
                target.repository.name(),
                target.number.as_u32()
            ),
            &body,
        )
        .await
    }
}

/// Suggestions first, then people, then teams; each account once, and never
/// the author, whom GitHub refuses to ask.
fn candidates(data: CandidatesData, team_source: Source) -> Candidates {
    let CandidateRepository {
        pull_request,
        assignable_users,
    } = data.repository.unwrap_or_default();
    let CandidatePull {
        author,
        suggested_reviewers,
    } = pull_request.unwrap_or_default();
    let author = author.map(|author| Requestable::User {
        login: author.login,
    });
    let teams = data
        .repository_owner
        .and_then(|owner| owner.teams)
        .map_or_else(Vec::new, |teams| teams.nodes);
    let person = |user: UserNode, source| Candidate {
        reviewer: Requestable::User { login: user.login },
        title: user.name.filter(|name| !name.trim().is_empty()),
        source,
    };
    let listed = suggested_reviewers
        .into_iter()
        .map(|suggestion| person(suggestion.reviewer, Source::Suggested))
        .chain(
            assignable_users
                .map_or_else(Vec::new, |users| users.nodes)
                .into_iter()
                .map(|user| person(user, Source::Match)),
        )
        .filter(|candidate| Some(&candidate.reviewer) != author.as_ref())
        .chain(teams.into_iter().map(|team| Candidate {
            title: Some(team.name).filter(|name| *name != team.combined_slug.team),
            reviewer: Requestable::Team {
                slug: team.combined_slug,
            },
            source: team_source,
        }))
        .scan(HashSet::new(), |seen, candidate| {
            Some(seen.insert(candidate.reviewer.clone()).then_some(candidate))
        })
        .flatten()
        .collect();
    Candidates { candidates: listed }
}

#[derive(Serialize)]
struct NoVariables {}

#[derive(Serialize)]
struct PullVariables<'a> {
    owner: &'a str,
    repo: &'a str,
    number: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CandidateVariables<'a> {
    owner: &'a str,
    repo: &'a str,
    number: u32,
    query: &'a str,
    searching: bool,
    teams_of: Option<[String; 1]>,
    limit: u32,
}

#[derive(Serialize)]
struct RequestVariables<'a> {
    id: &'a str,
    users: Vec<String>,
    teams: Vec<String>,
}

#[derive(Serialize)]
struct WithdrawBody {
    reviewers: Vec<String>,
    team_reviewers: Vec<String>,
}

#[derive(Deserialize)]
struct ViewerData {
    viewer: LoginNode,
}

#[derive(Deserialize)]
struct LoginNode {
    login: String,
}

#[derive(Deserialize)]
struct PullIdData {
    repository: Option<PullIdRepository>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PullIdRepository {
    pull_request: Option<PullId>,
}

#[derive(Deserialize)]
struct PullId {
    id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CandidatesData {
    repository: Option<CandidateRepository>,
    /// `None` for a repository a user owns, and no `teams` then.
    repository_owner: Option<CandidateOwner>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CandidateRepository {
    pull_request: Option<CandidatePull>,
    /// Present only while searching.
    assignable_users: Option<Nodes<UserNode>>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CandidatePull {
    /// `None` for a deleted account.
    author: Option<LoginNode>,
    suggested_reviewers: Vec<Suggestion>,
}

#[derive(Deserialize)]
struct Suggestion {
    reviewer: UserNode,
}

#[derive(Deserialize)]
struct UserNode {
    login: String,
    name: Option<String>,
}

#[derive(Deserialize)]
struct CandidateOwner {
    teams: Option<Nodes<TeamNode>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TeamNode {
    combined_slug: TeamSlug,
    name: String,
}

#[derive(Deserialize)]
struct Nodes<T> {
    nodes: Vec<T>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn slug(value: &str) -> TeamSlug {
        TeamSlug::try_from(value.to_owned()).unwrap()
    }

    #[test]
    fn team_slugs_need_an_organization_and_one_team() {
        assert_eq!(slug("acme/platform").to_string(), "acme/platform");
        for invalid in ["platform", "/platform", "acme/", "acme/a/b"] {
            assert!(TeamSlug::try_from(invalid.to_owned()).is_err(), "{invalid}");
        }
    }

    #[test]
    fn candidates_list_suggestions_people_then_teams_once_without_the_author() {
        let data: CandidatesData = serde_json::from_value(serde_json::json!({
            "repository": {
                "pullRequest": {
                    "author": { "login": "ada" },
                    "suggestedReviewers": [
                        { "reviewer": { "login": "grace", "name": "Grace Hopper" } }
                    ]
                },
                "assignableUsers": { "nodes": [
                    { "login": "ada", "name": "Ada" },
                    { "login": "grace", "name": "Grace Hopper" },
                    { "login": "linus", "name": " " }
                ] }
            },
            "repositoryOwner": { "teams": { "nodes": [
                { "combinedSlug": "acme/platform", "name": "platform" },
                { "combinedSlug": "acme/web", "name": "Web Team" }
            ] } }
        }))
        .unwrap();
        assert_eq!(
            candidates(data, Source::Match).candidates,
            [
                Candidate {
                    reviewer: Requestable::User {
                        login: "grace".to_owned()
                    },
                    title: Some("Grace Hopper".to_owned()),
                    source: Source::Suggested,
                },
                Candidate {
                    reviewer: Requestable::User {
                        login: "linus".to_owned()
                    },
                    title: None,
                    source: Source::Match,
                },
                Candidate {
                    reviewer: Requestable::Team {
                        slug: slug("acme/platform")
                    },
                    title: None,
                    source: Source::Match,
                },
                Candidate {
                    reviewer: Requestable::Team {
                        slug: slug("acme/web")
                    },
                    title: Some("Web Team".to_owned()),
                    source: Source::Match,
                },
            ]
        );
    }

    #[test]
    fn a_user_owned_repository_has_no_teams() {
        let data: CandidatesData = serde_json::from_value(serde_json::json!({
            "repository": { "pullRequest": { "author": null, "suggestedReviewers": [] } },
            "repositoryOwner": {}
        }))
        .unwrap();
        assert_eq!(candidates(data, Source::YourTeam).candidates, []);
    }

    #[test]
    fn changes_decode_users_and_teams() {
        let change: ReviewerChange = serde_json::from_str(
            r#"{"_tag":"Withdraw","reviewer":{"_tag":"Team","slug":"acme/web"}}"#,
        )
        .unwrap();
        assert_eq!(
            change,
            ReviewerChange::Withdraw {
                reviewer: Requestable::Team {
                    slug: slug("acme/web")
                }
            }
        );
        assert!(
            serde_json::from_str::<ReviewerChange>(
                r#"{"_tag":"Request","reviewer":{"_tag":"Team","slug":"web"}}"#
            )
            .is_err()
        );
    }
}
