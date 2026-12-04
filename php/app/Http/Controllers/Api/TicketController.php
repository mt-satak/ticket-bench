<?php

namespace App\Http\Controllers\Api;

use App\Actions\ReserveTicket;
use App\Http\Controllers\Controller;
use App\Http\Requests\StoreTicketRequest;
use App\Models\Event;
use Illuminate\Database\UniqueConstraintViolationException;
use Illuminate\Http\JsonResponse;
use Illuminate\Validation\ValidationException;

class TicketController extends Controller
{
    /**
     * 申し込み。成功は 201、満席は 409（SoldOutException）、同じ email の重複は 422。
     */
    public function store(StoreTicketRequest $request, Event $event, ReserveTicket $reserve): JsonResponse
    {
        try {
            $ticket = $reserve($event, $request->validated());
        } catch (UniqueConstraintViolationException) {
            throw ValidationException::withMessages([
                'email' => ['The email has already been taken.'],
            ]);
        }

        return response()->json([
            'data' => [
                'id' => $ticket->id,
                'event_id' => $ticket->event_id,
                'code' => $ticket->code,
                'qr_url' => "/api/tickets/{$ticket->code}/qr.png",
            ],
        ], 201);
    }
}
