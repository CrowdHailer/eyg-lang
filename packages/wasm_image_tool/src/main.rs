//! Image filters as a WASI command.
//!
//! The directory given to the module is mounted as `/`, all paths are relative to it.
//! Images are read as PNG or JPEG and always written as PNG.
//! Every operation is a pure function of the input bytes, so a run can be replayed.

use image::imageops::{self, FilterType};
use image::{DynamicImage, GenericImageView, ImageFormat, ImageReader, Rgb, RgbImage};
use std::process::ExitCode;

const USAGE: &str = "usage:
  image-tool info <image>...
  image-tool thumbnail <in> <out> <size>
  image-tool filter <mono|sepia|blur|edges|invert|pop> <in> <out>
  image-tool contact <out> <columns> <size> <image>...
";

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    match run(&arguments) {
        Ok(()) => ExitCode::SUCCESS,
        Err(reason) => {
            eprintln!("image-tool: {reason}");
            ExitCode::FAILURE
        }
    }
}

fn run(arguments: &[&str]) -> Result<(), String> {
    match arguments {
        ["info", images @ ..] if !images.is_empty() => {
            for path in images {
                let image = open(path)?;
                let (width, height) = image.dimensions();
                println!("{path} {width}x{height}");
            }
            Ok(())
        }
        ["thumbnail", input, output, size] => {
            let size = number(size)?;
            let image = open(input)?.resize(size, size, FilterType::Lanczos3);
            save(&image, output)
        }
        ["filter", name, input, output] => {
            let image = filter(name, open(input)?)?;
            save(&image, output)
        }
        ["contact", output, columns, size, images @ ..] if !images.is_empty() => {
            let images = images
                .iter()
                .map(|path| open(path))
                .collect::<Result<Vec<_>, _>>()?;
            let sheet = contact(&images, number(columns)?, number(size)?);
            save(&DynamicImage::ImageRgb8(sheet), output)
        }
        _ => Err(format!("invalid arguments\n{USAGE}")),
    }
}

fn number(text: &str) -> Result<u32, String> {
    match text.parse() {
        Ok(n) if n > 0 && n <= 4096 => Ok(n),
        _ => Err(format!("{text} is not a size between 1 and 4096")),
    }
}

fn open(path: &str) -> Result<DynamicImage, String> {
    let reader = ImageReader::open(path).map_err(|e| format!("{path}: {e}"))?;
    let reader = reader
        .with_guessed_format()
        .map_err(|e| format!("{path}: {e}"))?;
    reader.decode().map_err(|e| format!("{path}: {e}"))
}

fn save(image: &DynamicImage, path: &str) -> Result<(), String> {
    let (width, height) = image.dimensions();
    image
        .save_with_format(path, ImageFormat::Png)
        .map_err(|e| format!("{path}: {e}"))?;
    println!("wrote {path} {width}x{height}");
    Ok(())
}

fn filter(name: &str, image: DynamicImage) -> Result<DynamicImage, String> {
    let image = match name {
        "mono" => DynamicImage::ImageRgb8(image.grayscale().to_rgb8()),
        "sepia" => DynamicImage::ImageRgb8(sepia(image.to_rgb8())),
        "blur" => image.blur(6.0),
        "edges" => edges(&image),
        "invert" => {
            let mut image = image;
            image.invert();
            image
        }
        "pop" => DynamicImage::ImageRgb8(pop(&image)),
        _ => return Err(format!("unknown filter {name}\n{USAGE}")),
    };
    Ok(image)
}

fn sepia(mut image: RgbImage) -> RgbImage {
    for pixel in image.pixels_mut() {
        let [r, g, b] = pixel.0.map(f32::from);
        let tone = |x: f32, y: f32, z: f32| (r * x + g * y + b * z).min(255.0) as u8;
        *pixel = Rgb([
            tone(0.393, 0.769, 0.189),
            tone(0.349, 0.686, 0.168),
            tone(0.272, 0.534, 0.131),
        ]);
    }
    image
}

/// Dark lines where the brightness changes, like a pencil sketch.
fn edges(image: &DynamicImage) -> DynamicImage {
    let gray = image.grayscale().blur(1.0).to_luma8();
    let (width, height) = gray.dimensions();
    let at = |x: i64, y: i64| {
        let x = x.clamp(0, i64::from(width) - 1) as u32;
        let y = y.clamp(0, i64::from(height) - 1) as u32;
        f32::from(gray.get_pixel(x, y).0[0])
    };
    let sketch = RgbImage::from_fn(width, height, |x, y| {
        let (x, y) = (i64::from(x), i64::from(y));
        let gx = at(x + 1, y - 1) + 2.0 * at(x + 1, y) + at(x + 1, y + 1)
            - at(x - 1, y - 1)
            - 2.0 * at(x - 1, y)
            - at(x - 1, y + 1);
        let gy = at(x - 1, y + 1) + 2.0 * at(x, y + 1) + at(x + 1, y + 1)
            - at(x - 1, y - 1)
            - 2.0 * at(x, y - 1)
            - at(x + 1, y - 1);
        let strength = ((gx * gx + gy * gy).sqrt() * 1.5).min(255.0);
        let value = 255 - strength as u8;
        Rgb([value, value, value])
    });
    DynamicImage::ImageRgb8(sketch)
}

/// Four copies of the image in a grid, each with its colours rotated.
fn pop(image: &DynamicImage) -> RgbImage {
    let (width, height) = image.dimensions();
    let (half_width, half_height) = (width.div_ceil(2), height.div_ceil(2));
    let small = image.resize_exact(half_width, half_height, FilterType::Triangle);
    let small = small.adjust_contrast(35.0).to_rgb8();
    let mut grid = RgbImage::new(half_width * 2, half_height * 2);
    for (i, degrees) in [0, 90, 180, 270].into_iter().enumerate() {
        let tile = imageops::huerotate(&small, degrees);
        let x = (i as u32 % 2) * half_width;
        let y = (i as u32 / 2) * half_height;
        imageops::overlay(&mut grid, &tile, x.into(), y.into());
    }
    grid
}

/// Thumbnails in a grid of square cells, centred on a dark background.
fn contact(images: &[DynamicImage], columns: u32, size: u32) -> RgbImage {
    let gap = (size / 16).max(4);
    let columns = columns.min(images.len() as u32);
    let rows = (images.len() as u32).div_ceil(columns);
    let cell = size + gap;
    let mut sheet =
        RgbImage::from_pixel(columns * cell + gap, rows * cell + gap, Rgb([24, 24, 27]));
    for (i, image) in images.iter().enumerate() {
        let thumbnail = image.resize(size, size, FilterType::Lanczos3).to_rgb8();
        let (width, height) = thumbnail.dimensions();
        let x = gap + (i as u32 % columns) * cell + (size - width) / 2;
        let y = gap + (i as u32 / columns) * cell + (size - height) / 2;
        imageops::overlay(&mut sheet, &thumbnail, x.into(), y.into());
    }
    sheet
}
