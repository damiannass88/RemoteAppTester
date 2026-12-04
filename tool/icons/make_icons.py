"""Ikony RemoteAppTester z jednego obrazu: granatowe „RT” na złotym tle.

Źródło: tool/icons/source/icon-full.png — kwadrat (najlepiej ≥ 1024 px), pełne tło bez zaokrągleń.
Z niego skrypt sam wyciąga:
  - litery (granat → maska) — warstwa przednia i monochromatyczna ikony adaptacyjnej Androida;
  - tło bez liter (wypełnione gładko z otoczenia) — warstwa tylna ikony adaptacyjnej.

Tworzy (nadpisuje):
  android_app/android/app/src/main/res/mipmap-*/        — ikona (stara) + warstwy ikony adaptacyjnej
  android_app/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml
  desktop_app/windows/runner/resources/app_icon.ico     — okno i plik .exe
  desktop_app/assets/tray_icon.ico                      — zasobnik systemowy
  docs/assets/icon-512.png                              — README

Uruchom z katalogu repozytorium:  python tool/icons/make_icons.py   (wymaga Pillow i numpy)
"""
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
RES = os.path.join(ROOT, 'android_app', 'android', 'app', 'src', 'main', 'res')
SOURCE = os.path.join(ROOT, 'tool', 'icons', 'source', 'icon-full.png')

MASTER = 1024
# Litery to piksele ciemne w kanale czerwonym (granat ~R 5, złoto R ≥ 170): liniowo między progami.
LETTER_R_SOLID = 40
LETTER_R_NONE = 140
# Ikona adaptacyjna: 108 dp, launcher pokazuje koło 72 dp. Przekątna liter mieści się w 68 dp.
ADAPTIVE_DIAGONAL = 68 / 108


def load_master():
    img = Image.open(SOURCE).convert('RGB')
    w, h = img.size
    side = min(w, h)
    img = img.crop(((w - side) // 2, (h - side) // 2, (w - side) // 2 + side, (h - side) // 2 + side))
    return img.resize((MASTER, MASTER), Image.LANCZOS)


def letters_alpha(master):
    """Maska liter (0..255) z wygładzonymi krawędziami."""
    red = np.asarray(master, dtype=np.float32)[:, :, 0]
    a = np.clip((LETTER_R_NONE - red) / (LETTER_R_NONE - LETTER_R_SOLID), 0, 1)
    return Image.fromarray((a * 255).round().astype(np.uint8), 'L')


def letters_color(master, alpha):
    px = np.asarray(master).reshape(-1, 3)
    solid = np.asarray(alpha).reshape(-1) == 255
    return tuple(int(v) for v in np.median(px[solid], axis=0))


def background_only(master, alpha):
    """Tło bez liter: obszar liter (z cieniem) wypełniony gładko z otoczenia (równanie Laplace'a)."""
    work = 256
    small = np.asarray(master.resize((work, work), Image.LANCZOS), dtype=np.float64)
    hole = alpha.resize((work, work), Image.BILINEAR).point(lambda v: 255 if v > 8 else 0)
    hole = np.asarray(hole.filter(ImageFilter.MaxFilter(17))) > 0  # z zapasem na cień liter
    filled = small.copy()
    filled[hole] = small[~hole].mean(axis=0)
    for _ in range(3000):
        avg = (np.roll(filled, 1, 0) + np.roll(filled, -1, 0) + np.roll(filled, 1, 1) + np.roll(filled, -1, 1)) / 4
        # Brzegi obrazu: bez zawijania — kopiujemy sąsiada z wnętrza.
        avg[0], avg[-1], avg[:, 0], avg[:, -1] = filled[1], filled[-2], filled[:, 1], filled[:, -2]
        filled[hole] = avg[hole]
    smooth = Image.fromarray(filled.clip(0, 255).round().astype(np.uint8), 'RGB')
    # Całe tło z gładkiej wersji (bez śladów krawędzi liter), lekko rozmyte przy powiększeniu.
    return smooth.filter(ImageFilter.GaussianBlur(4)).resize((MASTER, MASTER), Image.BICUBIC)


def rounded(img, size, radius_ratio=0.22):
    """Ikona z zaokrąglonymi rogami — stara ikona Androida, Windows, README."""
    big = max(size * 4, MASTER) if size < 512 else size
    src = img.convert('RGBA').resize((big, big), Image.LANCZOS)
    mask = Image.new('L', (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=big * radius_ratio, fill=255)
    out = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    out.paste(src, (0, 0), mask)
    return out.resize((size, size), Image.LANCZOS) if big != size else out


def centered_letters(alpha, color, size):
    """Litery wyśrodkowane w strefie bezpiecznej warstwy adaptacyjnej [size]×[size]."""
    box = alpha.getbbox()
    crop = alpha.crop(box)
    cw, ch = crop.size
    scale = ADAPTIVE_DIAGONAL * size / (cw ** 2 + ch ** 2) ** 0.5
    nw, nh = max(1, round(cw * scale)), max(1, round(ch * scale))
    crop = crop.resize((nw, nh), Image.LANCZOS)
    layer = Image.new('RGBA', (size, size), color + (0,))
    fill = Image.new('RGBA', (nw, nh), color + (255,))
    fill.putalpha(crop)
    layer.paste(fill, ((size - nw) // 2, (size - nh) // 2))
    return layer


def main():
    master = load_master()
    alpha = letters_alpha(master)
    navy = letters_color(master, alpha)
    background = background_only(master, alpha)

    densities = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
    for name, factor in densities.items():
        folder = os.path.join(RES, f'mipmap-{name}')
        os.makedirs(folder, exist_ok=True)
        rounded(master, round(48 * factor)).save(os.path.join(folder, 'ic_launcher.png'), optimize=True)
        layer = round(108 * factor)
        centered_letters(alpha, navy, layer).save(os.path.join(folder, 'ic_launcher_foreground.png'), optimize=True)
        background.resize((layer, layer), Image.LANCZOS).save(os.path.join(folder, 'ic_launcher_background.png'), optimize=True)
        centered_letters(alpha, (255, 255, 255), layer).save(os.path.join(folder, 'ic_launcher_monochrome.png'), optimize=True)
    anydpi = os.path.join(RES, 'mipmap-anydpi-v26')
    os.makedirs(anydpi, exist_ok=True)
    with open(os.path.join(anydpi, 'ic_launcher.xml'), 'w', encoding='utf-8', newline='\n') as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n'
                '<!-- Wygenerowane przez tool/icons/make_icons.py. -->\n'
                '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
                '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
                '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
                '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />\n'
                '</adaptive-icon>\n')

    sizes = [(16, 16), (20, 20), (24, 24), (32, 32), (40, 40), (48, 48), (64, 64), (128, 128), (256, 256)]
    icon = rounded(master, MASTER)
    for target in ['desktop_app/windows/runner/resources/app_icon.ico', 'desktop_app/assets/tray_icon.ico']:
        icon.save(os.path.join(ROOT, target), format='ICO', sizes=sizes)
    os.makedirs(os.path.join(ROOT, 'docs', 'assets'), exist_ok=True)
    icon.resize((512, 512), Image.LANCZOS).save(os.path.join(ROOT, 'docs', 'assets', 'icon-512.png'), optimize=True)
    print('Ikony gotowe.')


if __name__ == '__main__':
    main()
