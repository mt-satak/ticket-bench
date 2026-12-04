use laravel::prelude::*;
use serde_json::json;

use crate::http::handlers::{events, ticket_qr, tickets};

pub fn routes(route: &mut Router) {
    route.get("/events", events::index);
    route.get("/events/{event}", events::show);
    route.post("/events/{event}/tickets", tickets::store);
    route.get("/tickets/{ticket:code}/qr.png", ticket_qr::show);

    route.get("/health", async || Json(json!({ "status": "ok" })));
    route.get("/version", async || Json(json!({ "laravel": laravel::VERSION })));

    route.fallback(async || laravel::abort(404));
}
