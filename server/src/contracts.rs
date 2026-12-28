//! Rust-generated JSON payloads that Elm decoder tests consume, so the wire
//! format cannot drift between the two languages unnoticed.

use std::{fs, path::Path, sync::Arc};

use serde::Serialize;

use crate::{
    analysis::{AnalysisFeature, AnalysisSnapshot, FileAnalysis},
    api::{
        repository::SourceControlResponse,
        review::{CommentsResponse, CommitsResponse, HeadFreshness, RevisionResponse},
    },
    character_diff::{CharacterRange, LineWords, WordChanges},
    error::{AppError, AppResult},
    file_role::FileRole,
    github::{
        Access, Approval, ApprovalBlock, Blocker, Bot, Candidate, CandidateSource, Candidates,
        CommentAnchor, CommentSide, Landing, MergeMethod, MergeState, PullNumber, PullRequestState,
        PullRequestStatus, PullReviewer, PullStage, PullStatus, PullsPage, Readiness,
        RepositoryPullRequest, RepositoryPullsPage, Requestable, ReviewComment, ReviewRequests,
        ReviewerName, ReviewerState, Stack, StackEntry, TeamSlug,
        activity::{Activity, Check, Detail, Event, ViewResult, ViewState, ViewedFile},
        review_requests::{Account, Ci, Repository, RequestedPull, Reviewer, Round, Summary},
        reviews::{ReviewId, ThreadStatus},
    },
    hunks::{FunctionTarget, HunkKind, HunkNote},
    local::{
        Branch, BranchPresence, Checkout, History, RemoteState, RepositoryCommit,
        RepositoryCommits, SourceControlStatus, WorkingTreeChanges,
    },
    lockfile::DependencyChange,
    semantic::{
        MoveMatch, MovedBlock, SemanticChange, SemanticResult,
        signals::{Construct, Signal, Visibility},
    },
    settings::{self, SettingsDocument},
    source_presentation::{FilePresentation, SourcePresentationResult},
    types::{
        BranchName, FileChange, FileStatus, Oid, PullCommit, RelativePath, RepositorySlug,
        ReviewDocument, ReviewRevision, ReviewSource, Side, SourceRange, Timestamp,
    },
    updates::{Method, Report},
};

pub fn write(path: &Path) -> AppResult<()> {
    fs::write(path, render()?)
        .map_err(|error| AppError::internal(format!("Could not write contract fixtures: {error}")))
}

pub fn check(path: &Path) -> AppResult<()> {
    let actual = fs::read_to_string(path).map_err(|error| {
        AppError::internal(format!(
            "Could not read {}: {error}. Run bun run contracts:write.",
            path.display()
        ))
    })?;
    if actual == render()? {
        Ok(())
    } else {
        Err(AppError::internal(
            "Rust/Elm contract fixtures are stale. Run bun run contracts:write.",
        ))
    }
}

fn definition_target() -> crate::semantic::definitions::Target {
    crate::semantic::definitions::Target {
        path: RelativePath::parse("src/lib.rs").expect("fixture path"),
        line: 12,
        signature: "fn compute() {".into(),
    }
}

type Fixture = (&'static str, fn() -> AppResult<String>);

const FIXTURES: &[Fixture] = &[
    ("definitionJump", || {
        json(&crate::semantic::definitions::Resolution::Jump {
            target: definition_target(),
        })
    }),
    ("definitionCandidates", || {
        json(&crate::semantic::definitions::Resolution::Candidates {
            name: "compute".into(),
            targets: vec![definition_target()],
        })
    }),
    ("updateCurrent", || {
        json(&Report::Current { current: "1.0.0" })
    }),
    ("updateAvailable", || {
        json(&Report::Available {
            current: "1.0.0",
            latest: semver::Version::new(1, 1, 0),
            method: Method::Binary,
        })
    }),
    ("updateHomebrew", || {
        json(&Report::Available {
            current: "1.0.0",
            latest: semver::Version::new(1, 1, 0),
            method: Method::Homebrew,
        })
    }),
    ("updateManual", || {
        json(&Report::Available {
            current: "1.0.0",
            latest: semver::Version::new(1, 1, 0),
            method: Method::Manual,
        })
    }),
    ("updateRestarting", || {
        json(&Report::Restarting {
            latest: semver::Version::new(1, 1, 0),
        })
    }),
    ("analysisSnapshot", || json(&analysis_snapshot())),
    ("highlights", || {
        json(&crate::semantic::highlights::Highlights {
            sampled: 2,
            eligible: 3,
            items: vec![crate::semantic::highlights::Highlight {
                label: "run".to_owned(),
                location: crate::semantic::navigation::Location {
                    path: path("src/main.rs"),
                    side: Side::New,
                    line: 4,
                },
                change: crate::types::NonEmptyText::parse("let guard = writer.lock();").unwrap(),
                summary: crate::types::NonEmptyText::parse("The writer now acquires a lock.")
                    .unwrap(),
            }],
        })
    }),
    ("pullCommits", || json(&pull_commits())),
    ("pullStatus", || {
        json(&pull_status(MergeState::Open {
            readiness: Readiness::Ready,
            landing: Landing::Merge {
                methods: vec![MergeMethod::Squash, MergeMethod::Rebase],
            },
        }))
    }),
    ("pullStatusAutoMerge", || {
        json(&pull_status(MergeState::AutoMergeEnabled {
            method: Some(MergeMethod::Squash),
        }))
    }),
    ("pullStatusMerged", || {
        json(&PullStatus {
            approval: Approval::Unavailable {
                reason: ApprovalBlock::Merged,
            },
            ..pull_status(MergeState::Merged)
        })
    }),
    ("pullStatusQueued", || {
        json(&PullStatus {
            approval: Approval::Unavailable {
                reason: ApprovalBlock::Queued,
            },
            ..pull_status(MergeState::Queued { position: Some(2) })
        })
    }),
    ("pullStatusReadOnly", || {
        json(&PullStatus {
            access: Access::ReadOnly,
            approval: Approval::Unavailable {
                reason: ApprovalBlock::OwnPullRequest,
            },
            ..pull_status(MergeState::Open {
                readiness: Readiness::Blocked {
                    by: vec![Blocker::ChangesRequested, Blocker::ChecksPending],
                },
                landing: Landing::Unavailable,
            })
        })
    }),
    ("pullStatusWaiting", || {
        json(&PullStatus {
            approval: Approval::Unavailable {
                reason: ApprovalBlock::AlreadyApproved,
            },
            ..pull_status(MergeState::Open {
                readiness: Readiness::Blocked {
                    by: vec![Blocker::ReviewRequired, Blocker::ChecksFailing],
                },
                landing: Landing::EnqueueWhenReady,
            })
        })
    }),
    ("pullStatusHeldByRule", || {
        json(&pull_status(MergeState::Open {
            readiness: Readiness::Blocked {
                by: vec![Blocker::BranchRule],
            },
            landing: Landing::Unavailable,
        }))
    }),
    ("reviewerCandidates", || {
        json(&Candidates {
            candidates: vec![
                Candidate {
                    reviewer: Requestable::User {
                        login: "grace".to_owned(),
                    },
                    title: Some("Grace Hopper".to_owned()),
                    source: CandidateSource::Suggested,
                },
                Candidate {
                    reviewer: Requestable::User {
                        login: "linus".to_owned(),
                    },
                    title: None,
                    source: CandidateSource::Match,
                },
                Candidate {
                    reviewer: Requestable::Team {
                        slug: TeamSlug::try_from("acme/web".to_owned()).expect("a team slug"),
                    },
                    title: Some("Web Team".to_owned()),
                    source: CandidateSource::YourTeam,
                },
            ],
        })
    }),
    ("pullStatusClosed", || {
        json(&PullStatus {
            approval: Approval::Unavailable {
                reason: ApprovalBlock::Closed,
            },
            ..pull_status(MergeState::Closed)
        })
    }),
    ("repositoryCommits", || json(&repository_commits())),
    ("repositoryPulls", || json(&repository_pulls())),
    ("threadStatus", || json(&ThreadStatus { resolved: true })),
    ("viewResult", || json(&ViewResult { viewed: true })),
    ("activity", || {
        let event = |detail| Event {
            author: "agent".into(),
            at: timestamp("2026-08-10T12:00:00Z"),
            detail,
        };
        json(&Activity {
            head_oid: oid('2'),
            last_review: Some(oid('1')),
            files: vec![
                ViewedFile {
                    path: path("a.rs"),
                    viewer_viewed_state: ViewState::Viewed,
                },
                ViewedFile {
                    path: path("b.rs"),
                    viewer_viewed_state: ViewState::Dismissed,
                },
                ViewedFile {
                    path: path("c.rs"),
                    viewer_viewed_state: ViewState::Unviewed,
                },
            ],
            events: vec![
                event(Detail::Action {
                    label: "requested a review",
                }),
                event(Detail::Comment {
                    body_html: "<p>Please check</p>".into(),
                    url: "https://github.com/acme/demo/pull/42#issuecomment-5".into(),
                }),
                event(Detail::Commit {
                    title: "Fix".into(),
                    oid: oid('1'),
                }),
                event(Detail::Review {
                    id: ReviewId::parse("7"),
                    body_html: "<p>Looks good</p>".into(),
                    url: "https://github.com/acme/demo/pull/42#pullrequestreview-7".into(),
                    state: "APPROVED".into(),
                }),
            ],
            checks: vec![Check {
                name: "Tests".into(),
                state: "SUCCESS".into(),
                url: None,
            }],
        })
    }),
    ("reviewComments", || json(&review_comments())),
    ("reviewDocument", || json(&review_document())),
    ("reviewRequests", || json(&review_requests())),
    ("revisionBehind", || json(&revision_behind())),
    ("settingsDocument", || {
        json(&SettingsDocument {
            settings: settings::defaults("~/src".to_owned(), "/tmp/hunker/repositories".to_owned()),
            config_path: "/tmp/hunker/settings.json".to_owned(),
        })
    }),
    ("sourceControl", || {
        json(&source_control(RemoteState::Unavailable {
            checked_at: 1_786_363_200_000,
            error: "Could not resolve host".to_owned(),
        }))
    }),
    ("sourceControlNotChecked", || {
        json(&source_control(RemoteState::NotChecked))
    }),
];

fn render() -> AppResult<String> {
    // elm-format sorts exports independently of the order of definitions.
    let mut names = FIXTURES.iter().map(|(name, _)| *name).collect::<Vec<_>>();
    names.sort_unstable();
    let exposing = names.join(", ");
    let definitions = FIXTURES
        .iter()
        .map(|(name, fixture)| {
            let literal = serde_json::to_string(&fixture()?).map_err(|error| {
                AppError::internal(format!("Could not serialize contract fixture: {error}"))
            })?;
            Ok(format!("{name} : String\n{name} =\n    {literal}\n"))
        })
        .collect::<AppResult<Vec<_>>>()?;
    Ok(format!(
        "module Hunker.Generated.ContractFixtures exposing ({exposing})\n\n\n{}",
        definitions.join("\n\n")
    ))
}

fn json<T: Serialize>(value: &T) -> AppResult<String> {
    serde_json::to_string(value).map_err(|error| {
        AppError::internal(format!("Could not serialize contract fixture: {error}"))
    })
}

fn oid(digit: char) -> Oid {
    Oid::parse(digit.to_string().repeat(40)).expect("fixture OID is valid")
}

fn path(value: &str) -> RelativePath {
    RelativePath::parse(value).expect("fixture path is valid")
}

fn branch(value: &str) -> BranchName {
    BranchName::parse(value).expect("fixture branch is valid")
}

fn range(start_line: usize, end_line: usize) -> SourceRange {
    SourceRange {
        start_line,
        end_line,
        start_column: 1,
        end_column: 2,
    }
}

fn review_document() -> ReviewDocument {
    ReviewDocument {
        title: "Keep Rust and Elm contracts aligned".to_owned(),
        description_html: Some(
            "<h2>Summary</h2><p>Verify <strong>typed</strong> fixtures.</p>".to_owned(),
        ),
        author: "agent".to_owned(),
        base: "main".to_owned(),
        head: "typed-contracts".to_owned(),
        files: Arc::new(vec![
            FileChange {
                path: path("src/main.rs"),
                status: FileStatus::Modified,
                additions: 1,
                deletions: 1,
                patch: "@@ -1 +1 @@\n-old\n+new".to_owned(),
                role: FileRole::Source,
            },
            FileChange {
                path: path("src/new.rs"),
                status: FileStatus::Renamed {
                    previous_path: path("src/old.rs"),
                },
                additions: 0,
                deletions: 0,
                patch: String::new(),
                role: FileRole::Test,
            },
        ]),
        revision: ReviewRevision {
            base_oid: oid('1'),
            head_oid: oid('2'),
            head_ref: "typed-contracts".to_owned(),
        },
        source: ReviewSource::Local {
            path: "/Users/example/src/hunker".to_owned(),
        },
    }
}

fn review_requests() -> ReviewRequests {
    ReviewRequests {
        total: 1,
        pull_requests: vec![RequestedPull {
            repository: Repository {
                name_with_owner: RepositorySlug::parse("example/hunker")
                    .expect("valid fixture repository"),
            },
            history: Summary {
                round: Round::Commits(2),
                ci: Some(Ci::Success),
                unresolved: 1,
                more_threads: false,
                viewed: 3,
                total: 5,
                more_files: false,
            },
            number: PullNumber::parse("42").expect("valid fixture PR number"),
            title: "Improve the greeting".to_owned(),
            is_draft: false,
            reviewers: [Reviewer::You, Reviewer::Team("example/platform".into())].into(),
            author: Some(Account {
                login: "agent".to_owned(),
            }),
            updated_at: timestamp("2026-10-28T14:30:25Z"),
            additions: 12,
            deletions: 3,
        }],
    }
}

fn repository_pulls() -> RepositoryPullsPage {
    RepositoryPullsPage {
        state: PullRequestState::Open,
        page: PullsPage::default(),
        has_more: false,
        pull_requests: vec![
            RepositoryPullRequest {
                number: 42,
                title: "Keep contracts typed".to_owned(),
                author: "agent".to_owned(),
                avatar_url: Some("https://avatars.example/agent".to_owned()),
                status: PullRequestStatus::Draft,
                updated_at: timestamp("2026-08-10T12:00:00Z"),
                base: "main".to_owned(),
                head: "agent:typed-contracts".to_owned(),
                labels: vec!["rust".to_owned(), "elm".to_owned()],
            },
            RepositoryPullRequest {
                number: 41,
                title: "Merged earlier".to_owned(),
                author: "ghost".to_owned(),
                avatar_url: None,
                status: PullRequestStatus::Merged,
                updated_at: timestamp("2026-08-09T12:00:00Z"),
                base: "main".to_owned(),
                head: "ghost:older".to_owned(),
                labels: Vec::new(),
            },
        ],
    }
}

fn timestamp(value: &str) -> Timestamp {
    Timestamp::parse(value).expect("fixture timestamp is valid")
}

fn source_control(remote: RemoteState) -> SourceControlResponse {
    SourceControlResponse {
        status: SourceControlStatus {
            path: "/Users/example/src/hunker".to_owned(),
            checkout: Checkout::TrackingBranch {
                name: branch("main"),
                oid: oid('2'),
                upstream: "origin/main".to_owned(),
                ahead: 1,
                behind: 2,
            },
            branches: vec![
                Branch {
                    name: branch("main"),
                    presence: BranchPresence::Both,
                },
                Branch {
                    name: branch("feature/remote-only"),
                    presence: BranchPresence::Remote,
                },
            ],
            changes: WorkingTreeChanges {
                staged: 1,
                unstaged: 2,
                untracked: 3,
            },
            remote,
        },
    }
}

fn review_comments() -> CommentsResponse {
    let comment = |id: &str, anchor: CommentAnchor, resolved: bool| {
        ReviewComment {
        id: serde_json::from_str(id).expect("fixture comment ID is valid"),
        root_id: serde_json::from_str(id).expect("fixture comment ID is valid"),
        review_id: ReviewId::parse("7"),
        path: "src/main.rs".to_owned(),
        diff_hunk: match anchor {
            CommentAnchor::File => None,
            _ => Some("@@ -10,3 +10,3 @@ fn main() {\n     let value = 1;\n-    old(value);\n+    new(value);".to_owned()),
        },
        body_text: "Please keep this typed.".to_owned(),
        body_html: "<p>Please keep this typed.</p>".to_owned(),
        author: "reviewer".to_owned(),
        avatar_url: Some("https://avatars.example/reviewer".to_owned()),
        html_url: format!("https://github.com/acme/hunker/pull/42#discussion_r{id}"),
        created_at: timestamp("2026-08-10T12:00:00Z"),
        anchor,
        resolved,
        viewer_did_author: false,
    }
    };
    CommentsResponse {
        comments: vec![
            comment(
                "7",
                CommentAnchor::Current {
                    line: 12,
                    side: CommentSide::Right,
                },
                true,
            ),
            comment(
                "8",
                CommentAnchor::Outdated {
                    original_line: 3,
                    original_side: CommentSide::Left,
                },
                false,
            ),
            comment("9", CommentAnchor::File, false),
            comment(
                "10",
                CommentAnchor::CurrentRange {
                    start_line: 5,
                    start_side: CommentSide::Left,
                    line: 7,
                    side: CommentSide::Right,
                },
                false,
            ),
            comment(
                "11",
                CommentAnchor::OutdatedRange {
                    start_line: 8,
                    start_side: CommentSide::Left,
                    line: 10,
                    side: CommentSide::Left,
                },
                true,
            ),
        ],
    }
}

fn revision_behind() -> RevisionResponse {
    RevisionResponse::Local {
        path: "/Users/example/src/hunker".to_owned(),
        checked_at: 1_786_363_200_000,
        head: HeadFreshness::Behind {
            latest_head_oid: oid('3'),
        },
    }
}

fn pull_status(merge: MergeState) -> PullStatus {
    let user = |login: &str| {
        ReviewerName::Requestable(Requestable::User {
            login: login.to_owned(),
        })
    };
    PullStatus {
        merge,
        access: Access::Write,
        reviewers: vec![
            PullReviewer {
                name: user("ada"),
                state: ReviewerState::Approved,
            },
            PullReviewer {
                name: user("grace"),
                state: ReviewerState::ChangesRequested,
            },
            PullReviewer {
                name: user("linus"),
                state: ReviewerState::Commented,
            },
            PullReviewer {
                name: ReviewerName::Bot(Bot {
                    login: "review-bot".to_owned(),
                }),
                state: ReviewerState::Commented,
            },
            PullReviewer {
                name: ReviewerName::Requestable(Requestable::Team {
                    slug: TeamSlug::try_from("acme/platform".to_owned()).expect("a team slug"),
                }),
                state: ReviewerState::Requested,
            },
            PullReviewer {
                name: user("ken"),
                state: ReviewerState::Dismissed,
            },
        ],
        approval: Approval::Allowed,
        stack: Stack {
            trunk: "main".to_owned(),
            pulls: vec![
                StackEntry {
                    number: 41,
                    title: "Decode the boundary".to_owned(),
                    stage: PullStage::Open,
                },
                StackEntry {
                    number: 42,
                    title: "Type the boundary".to_owned(),
                    stage: PullStage::Open,
                },
                StackEntry {
                    number: 43,
                    title: "Render the boundary".to_owned(),
                    stage: PullStage::Draft,
                },
            ],
        },
    }
}

fn pull_commits() -> CommitsResponse {
    CommitsResponse {
        commits: vec![PullCommit {
            sha: oid('4'),
            message: "Type the boundary".to_owned(),
            author: "agent".to_owned(),
            avatar_url: None,
            authored_at: Some(timestamp("2026-08-10T12:00:00Z")),
            html_url:
                "https://github.com/acme/hunker/commit/4444444444444444444444444444444444444444"
                    .to_owned(),
        }],
    }
}

fn repository_commits() -> RepositoryCommits {
    RepositoryCommits {
        reference: oid('2'),
        history: History::Shallow,
        commits: vec![RepositoryCommit {
            sha: oid('2'),
            parents: vec![oid('1')],
            author_name: "Ada".to_owned(),
            author_email: "ada@example.com".to_owned(),
            authored_at: timestamp("2026-08-10T12:00:00Z"),
            subject: "Keep history typed".to_owned(),
        }],
    }
}

fn count(value: usize) -> std::num::NonZeroUsize {
    std::num::NonZeroUsize::new(value).expect("fixture counts are positive")
}

fn analysis_snapshot() -> AnalysisSnapshot {
    use crate::semantic::navigation::{Group, Kind, Location, Navigation, Site, Symbol, Usage};
    let location = Location {
        path: path("src/main.rs"),
        side: Side::New,
        line: 36,
    };
    let site = |kind| Site {
        kind,
        location: location.clone(),
        preview: "run()".into(),
    };
    AnalysisSnapshot {
        navigation: Navigation {
            edits: vec![crate::semantic::navigation::Edit {
                location: Location {
                    path: path("values.yaml"),
                    line: 7,
                    side: Side::New,
                },
                before: Some("version: 1".into()),
                after: "version: 2".into(),
            }],
            symbols: vec![Symbol {
                declaration: Some(crate::semantic::navigation::Declaration {
                    header: "fn run()".into(),
                    previous: Some("fn run(x: i32)".into()),
                    first_line: 36,
                    last_line: 39,
                }),
                name: "run".into(),
                label: "run".into(),
                kind: Kind::Function,
                location: location.clone(),
                signals: vec![Signal::SignatureChanged],
            }],
            references: [(
                "run".into(),
                vec![
                    site(Usage::Call),
                    site(Usage::Test),
                    site(Usage::Definition),
                    site(Usage::Reference),
                ],
            )]
            .into(),
            groups: vec![Group {
                pattern: "old → run".into(),
                matches: vec![site(Usage::Call), site(Usage::Call)],
                exceptions: vec![site(Usage::Reference)],
            }],
        },
        files: vec![
            FileAnalysis {
                path: path("src/main.rs"),
                semantic: AnalysisFeature::Complete {
                    value: SemanticResult::Parsed {
                        language: "Rust".to_owned(),
                        semantic_equal: false,
                        changes: vec![SemanticChange::Renamed {
                            kind: "function_item".to_owned(),
                            old_label: "before".to_owned(),
                            new_label: "after".to_owned(),
                            old_range: range(1, 3),
                            new_range: range(1, 3),
                        }],
                    },
                },
                syntax: AnalysisFeature::Complete {
                    value: FilePresentation {
                        old: SourcePresentationResult::Unsupported {
                            reason: "Syntax highlighting is unavailable for this language."
                                .to_owned(),
                        },
                        new: SourcePresentationResult::Unsupported {
                            reason: "Syntax highlighting is unavailable for this language."
                                .to_owned(),
                        },
                    },
                },
                word_diff: AnalysisFeature::Complete {
                    value: WordChanges {
                        old: vec![LineWords {
                            line: 1,
                            ranges: vec![CharacterRange { start: 0, end: 3 }],
                        }],
                        new: vec![LineWords {
                            line: 1,
                            ranges: vec![CharacterRange { start: 0, end: 3 }],
                        }],
                    },
                },
                hunks: AnalysisFeature::Complete {
                    value: vec![
                        HunkNote {
                            functions: vec![],
                            old_start: 1,
                            new_start: 1,
                            kind: HunkKind::Imports {
                                added: 2,
                                removed: 1,
                            },
                        },
                        HunkNote {
                            functions: vec![],
                            old_start: 20,
                            new_start: 21,
                            kind: HunkKind::Tests,
                        },
                        HunkNote {
                            functions: vec![],
                            old_start: 30,
                            new_start: 31,
                            kind: HunkKind::Formatting,
                        },
                        HunkNote {
                            functions: vec![FunctionTarget {
                                label: "run".into(),
                                side: Side::New,
                                line: 36,
                                signals: vec![
                                    Signal::Added {
                                        construct: Construct::Unsafe,
                                        count: count(1),
                                    },
                                    Signal::Added {
                                        construct: Construct::Panic,
                                        count: count(1),
                                    },
                                    Signal::Added {
                                        construct: Construct::Unwrap,
                                        count: count(2),
                                    },
                                    Signal::Added {
                                        construct: Construct::NonNull,
                                        count: count(1),
                                    },
                                    Signal::Removed {
                                        construct: Construct::Catch,
                                        count: count(1),
                                    },
                                    Signal::Added {
                                        construct: Construct::Lock,
                                        count: count(1),
                                    },
                                    Signal::VisibilityChanged {
                                        from: Visibility::Public,
                                        to: Visibility::Restricted,
                                    },
                                    Signal::VisibilityChanged {
                                        from: Visibility::Restricted,
                                        to: Visibility::Private,
                                    },
                                    Signal::SignatureChanged,
                                ],
                            }],
                            old_start: 35,
                            new_start: 36,
                            kind: HunkKind::Code,
                        },
                        HunkNote {
                            functions: vec![],
                            old_start: 40,
                            new_start: 41,
                            kind: HunkKind::Moved {
                                path: path("src/a.rs"),
                            },
                        },
                    ],
                },
                dependencies: AnalysisFeature::Skipped {
                    reason: "This file is not a lockfile Hunker can read.".to_owned(),
                },
            },
            FileAnalysis {
                path: path("Cargo.lock"),
                semantic: AnalysisFeature::Disabled,
                syntax: AnalysisFeature::Disabled,
                word_diff: AnalysisFeature::Disabled,
                hunks: AnalysisFeature::Disabled,
                dependencies: AnalysisFeature::Complete {
                    value: vec![
                        DependencyChange::Updated {
                            name: "serde".to_owned(),
                            from: vec!["1.0.200".to_owned()],
                            to: vec!["1.0.210".to_owned()],
                        },
                        DependencyChange::Added {
                            name: "tokio-util".to_owned(),
                            versions: vec!["0.7.0".to_owned()],
                        },
                        DependencyChange::Removed {
                            name: "old".to_owned(),
                            versions: vec!["0.1.0".to_owned()],
                        },
                    ],
                },
            },
        ],
        moves: vec![
            MovedBlock {
                from_path: path("src/a.rs"),
                to_path: path("src/b.rs"),
                from_line: 1,
                to_line: 4,
                from_line_count: 3,
                to_line_count: 3,
                preview: "fn moved() {".to_owned(),
                kind: "function_item".to_owned(),
                label: "moved".to_owned(),
                matched: MoveMatch::Exact,
            },
            MovedBlock {
                from_path: path("src/a.rs"),
                to_path: path("src/main.rs"),
                from_line: 12,
                to_line: 36,
                from_line_count: 1,
                to_line_count: 1,
                preview: "fn run() { a(); }".into(),
                kind: "function_item".into(),
                label: "run".into(),
                matched: MoveMatch::Changed {
                    patch: "@@ -1 +1 @@\n-fn run() { a(); }\n+fn run() { b(); }\n".into(),
                },
            },
        ],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_an_elm_module_from_rust_domain_values() {
        let source = render().unwrap();
        assert!(source.starts_with(
            "module Hunker.Generated.ContractFixtures exposing (activity, analysisSnapshot, "
        ));
        assert!(source.contains("reviewDocument : String"));
        assert!(source.contains("\\\"status\\\":\\\"renamed\\\""));
        assert!(source.ends_with("\"\n"));
    }
}
