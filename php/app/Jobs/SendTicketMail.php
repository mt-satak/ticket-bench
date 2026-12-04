<?php

namespace App\Jobs;

use App\Mail\TicketIssued;
use App\Models\Ticket;
use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Queue\Queueable;
use Illuminate\Support\Facades\Mail;

/**
 * 申し込みの確認メールを送るジョブ。
 *
 * Ticket はシリアライズ時に id だけ保存され、実行時に DB から引き直される（SerializesModels）。
 */
class SendTicketMail implements ShouldQueue
{
    use Queueable;

    public function __construct(public Ticket $ticket) {}

    public function handle(): void
    {
        Mail::to($this->ticket->email)->send(new TicketIssued($this->ticket));
    }
}
