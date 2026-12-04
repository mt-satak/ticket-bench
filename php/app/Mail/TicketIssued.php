<?php

namespace App\Mail;

use App\Models\Ticket;
use Illuminate\Bus\Queueable;
use Illuminate\Mail\Mailable;
use Illuminate\Mail\Mailables\Content;
use Illuminate\Mail\Mailables\Envelope;
use Illuminate\Queue\SerializesModels;

/**
 * 申し込みの確認メール。実際には送らず log メーラーに書き出す。
 *
 * Rust 版と処理をそろえるため、中身はチケットの値だけにする（イベントは引かない）。
 */
class TicketIssued extends Mailable
{
    use Queueable, SerializesModels;

    public function __construct(public Ticket $ticket) {}

    public function envelope(): Envelope
    {
        return new Envelope(
            subject: 'Your ticket',
        );
    }

    public function content(): Content
    {
        return new Content(
            text: 'mail.ticket-issued',
        );
    }
}
