<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Ticket;
use Endroid\QrCode\ErrorCorrectionLevel;
use Endroid\QrCode\QrCode;
use Endroid\QrCode\Writer\PngWriter;
use Illuminate\Http\Response;

class TicketQrController extends Controller
{
    /**
     * チケットコードの QR 画像（300×300 の PNG、誤り訂正レベル M）。
     *
     * CPU 処理の計測用なので、キャッシュせず毎回生成する（CDN にもキャッシュさせない）。
     */
    public function show(Ticket $ticket): Response
    {
        $qrCode = new QrCode(
            data: $ticket->code,
            errorCorrectionLevel: ErrorCorrectionLevel::Medium,
            // endroid は size の外側に margin を足すので、280 + 10 × 2 = 300px にする
            size: 280,
            margin: 10,
        );

        $png = (new PngWriter)->write($qrCode)->getString();

        // .png で終わる URL は Laravel Cloud の CDN が拡張子でキャッシュしうるので、明示的に止める
        return response($png, 200, [
            'Content-Type' => 'image/png',
            'Cache-Control' => 'no-store',
        ]);
    }
}
