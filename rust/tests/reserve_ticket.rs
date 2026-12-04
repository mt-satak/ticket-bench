use app::jobs::SendTicketMail;
use app::models::Event;
use laravel::queue;
use laravel::testing::prelude::*;

#[laravel::test]
async fn test_rejects_when_sold_out(app: Application) -> laravel::Result<()> {
    let event = Event::factory().capacity(3).create().await?;
    let url = format!("/api/events/{}/tickets", event.id);

    for i in 1..=3 {
        app.post(&url)
            .json(json!({ "name": format!("User {i}"), "email": format!("user{i}@example.com") }))
            .await
            .assert_created();
    }

    app.post(&url)
        .json(json!({ "name": "User 4", "email": "user4@example.com" }))
        .await
        .assert_status(409)
        .assert_exact_json(json!({ "message": "Sold out" }));

    assert_eq!(Event::find_or_fail(event.id).await?.reserved_count, 3);
    app.assert_database_count("tickets", 3).await;

    Ok(())
}

#[laravel::test]
async fn test_rejects_duplicate_email(app: Application) -> laravel::Result<()> {
    let event = Event::factory().create().await?;
    let url = format!("/api/events/{}/tickets", event.id);
    let payload = json!({ "name": "Satak", "email": "satak@example.com" });

    app.post(&url).json(payload.clone()).await.assert_created();

    app.post(&url)
        .json(payload)
        .await
        .assert_unprocessable()
        .assert_exact_json(json!({
            "message": "The email has already been taken.",
            "errors": { "email": ["The email has already been taken."] },
        }));

    // The duplicate is rolled back, so only one seat is taken...
    assert_eq!(Event::find_or_fail(event.id).await?.reserved_count, 1);
    app.assert_database_count("tickets", 1).await;

    Ok(())
}

#[laravel::test]
async fn test_dispatches_mail_job_on_success(app: Application) -> laravel::Result<()> {
    let queue = queue::fake();
    let event = Event::factory().create().await?;

    let response = app
        .post(format!("/api/events/{}/tickets", event.id))
        .json(json!({ "name": "Satak", "email": "satak@example.com" }))
        .await;
    response.assert_created();
    let ticket_id = response.json()["data"]["id"].as_u64();

    queue.assert_pushed_times::<SendTicketMail>(1);
    queue.assert_pushed_where::<SendTicketMail>(|job| Some(job.ticket.id) == ticket_id);

    Ok(())
}
