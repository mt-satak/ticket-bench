use laravel::config::Section;
use laravel::http::{Next, middleware};
use laravel::prelude::*;
use subtle::ConstantTimeEq;

use crate::config::bench::Bench;

#[middleware]
pub async fn ensure_bench_token(bench: Section<Bench>, request: Request, next: Next) -> laravel::Result<Response> {
    let Some(token) = bench.token.as_deref() else {
        laravel::abort!(404);
    };

    let given = request.header("x-bench-token").unwrap_or_default();

    if !bool::from(given.as_bytes().ct_eq(token.as_bytes())) {
        laravel::abort!(403);
    }

    Ok(next.run(request).await)
}
