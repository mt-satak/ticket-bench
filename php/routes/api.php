<?php

use App\Http\Controllers\Api\EventController;
use App\Http\Controllers\Api\TicketController;
use App\Http\Controllers\Api\TicketQrController;
use Illuminate\Support\Facades\Route;

Route::get('/events', [EventController::class, 'index']);
Route::get('/events/{event}', [EventController::class, 'show']);
Route::post('/events/{event}/tickets', [TicketController::class, 'store']);
Route::get('/tickets/{ticket:code}/qr.png', [TicketQrController::class, 'show']);

Route::get('/health', fn () => ['status' => 'ok']);
