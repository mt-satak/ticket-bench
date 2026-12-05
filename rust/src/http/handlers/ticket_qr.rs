use std::io::Cursor;

use image::{GrayImage, ImageFormat, Luma, imageops};
use laravel::config::Section;
use laravel::prelude::*;
use laravel::task;
use qrcode::{EcLevel, QrCode};

use crate::config::bench::Bench;
use crate::models::Ticket;

const IMAGE_SIZE: u32 = 300;
// Same layout as the PHP app's endroid/qr-code: a 280px code area plus a 10px margin on each side...
const CODE_AREA: u32 = 280;

pub async fn show(ticket: Ticket, bench: Section<Bench>) -> laravel::Result<Response> {
    let data = ticket.code.to_string();

    let png = if bench.qr_spawn_blocking {
        task::spawn_blocking(move || qr_png(&data)).await??
    } else {
        qr_png(&data)?
    };

    // A URL ending in .png may be cached by Laravel Cloud's CDN, so opt out explicitly...
    Ok(png.with_headers([("content-type", "image/png"), ("cache-control", "no-store")]))
}

fn qr_png(data: &str) -> laravel::Result<Vec<u8>> {
    let code = QrCode::with_error_correction_level(data, EcLevel::M)?;
    let module = CODE_AREA / code.width() as u32;
    let qr = code
        .render::<Luma<u8>>()
        .quiet_zone(false)
        .module_dimensions(module, module)
        .build();

    let mut canvas = GrayImage::from_pixel(IMAGE_SIZE, IMAGE_SIZE, Luma([255]));
    let offset = i64::from((IMAGE_SIZE - qr.width()) / 2);
    imageops::overlay(&mut canvas, &qr, offset, offset);

    let mut png = Vec::new();
    canvas.write_to(&mut Cursor::new(&mut png), ImageFormat::Png)?;

    Ok(png)
}
