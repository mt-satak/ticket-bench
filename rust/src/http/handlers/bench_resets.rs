use laravel::db;
use laravel::prelude::*;
use serde_json::{Value, json};

use crate::actions;

const TABLES: [&str; 6] = [
    "tickets",
    "events",
    "jobs",
    "job_batches",
    "job_batch_jobs",
    "failed_jobs",
];

pub async fn store() -> laravel::Result<Json<Value>> {
    db::default_connection()?
        .schema()
        .without_foreign_key_constraints(async |_| {
            for table in TABLES {
                db::table(table).truncate().await?;
            }

            Ok(())
        })
        .await?;

    actions::seed_bench_data().await?;

    Ok(Json(json!({ "status": "reset" })))
}
