use std::sync::Arc;

use axum::{
    Json, Router,
    extract::{Query, State},
    http::{HeaderMap, header},
    routing::get,
};
use semver::Version;
use serde::Deserialize;

use crate::{
    AppState,
    error::{AppError, AppResult},
    updates::Report,
};

pub fn routes() -> Router<Arc<AppState>> {
    Router::new().route("/api/updates", get(check).post(install))
}

#[derive(Deserialize)]
struct Check {
    #[serde(default)]
    refresh: bool,
}

async fn check(
    State(state): State<Arc<AppState>>,
    Query(query): Query<Check>,
) -> AppResult<Json<Report>> {
    state.updater.check(query.refresh).await.map(Json)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Install {
    version: Version,
}

async fn install(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    Json(request): Json<Install>,
) -> AppResult<Json<Report>> {
    let host = headers
        .get(header::HOST)
        .and_then(|value| value.to_str().ok());
    let origin = headers
        .get(header::ORIGIN)
        .and_then(|value| value.to_str().ok());
    if host.is_none() || origin.and_then(|url| url.strip_prefix("http://")) != host {
        return Err(AppError::bad_request(
            "Start updates from this Hunker window.",
        ));
    }
    // Closing the initiating tab must not interrupt a package manager upgrade.
    tokio::spawn(async move { state.updater.install(request.version).await })
        .await
        .map_err(|error| AppError::internal(error.to_string()))?
        .map(Json)
}
