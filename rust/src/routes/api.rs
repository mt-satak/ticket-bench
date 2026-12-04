use laravel::prelude::*;
use serde_json::json;

use crate::http::handlers::{bench_jobs, bench_resets, events, ticket_qr, tickets};
use crate::http::middleware::ensure_bench_token;

pub fn routes(route: &mut Router) {
    route.get("/events", events::index);
    route.get("/events/{event}", events::show);
    route.post("/events/{event}/tickets", tickets::store);
    route.get("/tickets/{ticket:code}/qr.png", ticket_qr::show);

    route.get("/health", async || Json(json!({ "status": "ok" })));
    route.get("/version", async || Json(json!({ "laravel": laravel::VERSION })));

    route.prefix("/bench").middleware(ensure_bench_token).group(|route| {
        route.post("/reset", bench_resets::store);
        route.post("/enqueue", bench_jobs::store);
        route.get("/queue", bench_jobs::index);
    });

    route.fallback(async || laravel::abort(404));
}
