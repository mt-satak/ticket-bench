<?php

namespace Tests\Feature;

use App\Jobs\SendTicketMail;
use App\Models\Event;
use App\Models\Ticket;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Queue;
use Tests\TestCase;

class ReserveTicketTest extends TestCase
{
    use RefreshDatabase;

    public function test_rejects_when_sold_out(): void
    {
        $event = Event::factory()->capacity(3)->create();

        for ($i = 1; $i <= 3; $i++) {
            $this->postJson("/api/events/{$event->id}/tickets", [
                'name' => "User {$i}",
                'email' => "user{$i}@example.com",
            ])->assertCreated();
        }

        $this->postJson("/api/events/{$event->id}/tickets", [
            'name' => 'User 4',
            'email' => 'user4@example.com',
        ])
            ->assertStatus(409)
            ->assertExactJson(['message' => 'Sold out']);

        $this->assertSame(3, $event->fresh()->reserved_count);
        $this->assertSame(3, $event->tickets()->count());
    }

    public function test_rejects_duplicate_email(): void
    {
        $event = Event::factory()->create();
        $payload = ['name' => 'Satak', 'email' => 'satak@example.com'];

        $this->postJson("/api/events/{$event->id}/tickets", $payload)->assertCreated();

        $this->postJson("/api/events/{$event->id}/tickets", $payload)
            ->assertUnprocessable()
            ->assertExactJson([
                'message' => 'The email has already been taken.',
                'errors' => ['email' => ['The email has already been taken.']],
            ]);

        // 重複した 2 回目はロールバックされ、席は 1 つだけ確保されている
        $this->assertSame(1, $event->fresh()->reserved_count);
        $this->assertSame(1, $event->tickets()->count());
    }

    public function test_dispatches_mail_job_on_success(): void
    {
        Queue::fake();
        $event = Event::factory()->create();

        $response = $this->postJson("/api/events/{$event->id}/tickets", [
            'name' => 'Satak',
            'email' => 'satak@example.com',
        ])->assertCreated();

        $ticket = Ticket::findOrFail($response->json('data.id'));

        Queue::assertCount(1);
        Queue::assertPushed(SendTicketMail::class, fn (SendTicketMail $job) => $job->ticket->is($ticket));
    }
}
