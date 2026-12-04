<?php

use App\Http\Controllers\Api\BenchController;
use App\Http\Controllers\Api\EventController;
use App\Http\Controllers\Api\TicketController;
use App\Http\Controllers\Api\TicketQrController;
use App\Http\Middleware\EnsureBenchToken;
use Illuminate\Support\Facades\Route;

Route::get('/events', [EventController::class, 'index']);
Route::get('/events/{event}', [EventController::class, 'show']);
Route::post('/events/{event}/tickets', [TicketController::class, 'store']);
Route::get('/tickets/{ticket:code}/qr.png', [TicketQrController::class, 'show']);

Route::get('/health', fn () => ['status' => 'ok']);

// 計測用（BENCH_TOKEN が未設定なら 404、X-Bench-Token が違えば 403）
Route::prefix('bench')->middleware(EnsureBenchToken::class)->group(function () {
    Route::post('/reset', [BenchController::class, 'reset']);
    Route::post('/enqueue', [BenchController::class, 'enqueue']);
    Route::get('/queue', [BenchController::class, 'queue']);
});
