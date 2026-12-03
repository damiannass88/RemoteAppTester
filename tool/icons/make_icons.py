"""Ikony RemoteAppTester z jednej geometrii: telefon testowy, na ekranie zielona strzałka
„instaluj” (nowa wersja trafia na telefon), z lewej fale sygnału (zdalnie, przez Tailscale).

Tworzy:
  docs/assets/icon.svg                                  — źródło do dokumentacji
  android_app/android/app/src/main/res/mipmap-*/        — ikona (stara) + warstwy ikony adaptacyjnej
  android_app/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml
  desktop_app/windows/runner/resources/app_icon.ico     — okno i plik .exe
  desktop_app/assets/tray_icon.ico                      — zasobnik systemowy

Uruchom z katalogu repozytorium:  python tool/icons/make_icons.py   (wymaga Pillow)
"""
import math
import os

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
RES = os.path.join(ROOT, 'android_app', 'android', 'app', 'src', 'main', 'res')

TOP = (91, 108, 240)       # #5B6CF0 — indygo (lewy górny róg)
BOTTOM = (30, 58, 138)     # #1E3A8A — granat projektu (prawy dolny róg)
SCREEN = (23, 37, 84)      # #172554
MINT = (52, 211, 153)      # #34D399 — „gotowe / zainstalowane”
WHITE = (255, 255, 255)

# Motyw w układzie 1000 jednostek, środek w (0, 0).
PHONE = dict(cx=95, cy=45, w=380, h=620, r=78)
SCREEN_INSET = dict(side=34, top=78, bottom=62, r=34)
WAVES = dict(cx=-290, cy=-320, dot=42, radii=(118, 196), stroke=46, start=-8, end=98)


def _gradient(size):
    """Gradient po przekątnej (lewy górny → prawy dolny)."""
    small = Image.new('RGB', (256, 256))
    px = small.load()
    for y in range(256):
        for x in range(256):
            t = (x + y) / 510
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM))
    return small.resize((size, size), Image.BICUBIC)


def _motif(draw, size, scale, color_phone=WHITE, color_screen=SCREEN, color_arrow=MINT, color_waves=WHITE, mono=False):
    """Rysuje telefon, strzałkę i fale na płótnie [size]×[size]; [scale] = jednostki → piksele."""
    k = size / 1000 * scale
    ox = oy = size / 2

    def pt(x, y):
        return (ox + x * k, oy + y * k)

    # Fale sygnału: kropka i dwa łuki skierowane do telefonu.
    w = WAVES
    cx, cy = pt(w['cx'], w['cy'])
    d = w['dot'] * k
    draw.ellipse((cx - d, cy - d, cx + d, cy + d), fill=color_waves)
    for radius in w['radii']:
        rr = radius * k
        draw.arc((cx - rr, cy - rr, cx + rr, cy + rr), w['start'], w['end'], fill=color_waves, width=round(w['stroke'] * k))
        # Zaokrąglone końce łuku.
        for angle in (w['start'], w['end']):
            a = math.radians(angle)
            ex, ey = cx + rr * math.cos(a), cy + rr * math.sin(a)
            # Pillow rysuje łuk do środka od promienia — koniec leży pół grubości wewnątrz.
            inner = rr - w['stroke'] * k / 2
            ex, ey = cx + inner * math.cos(a), cy + inner * math.sin(a)
            h = w['stroke'] * k / 2
            draw.ellipse((ex - h, ey - h, ex + h, ey + h), fill=color_waves)

    # Telefon.
    p = PHONE
    x0, y0 = pt(p['cx'] - p['w'] / 2, p['cy'] - p['h'] / 2)
    x1, y1 = pt(p['cx'] + p['w'] / 2, p['cy'] + p['h'] / 2)
    draw.rounded_rectangle((x0, y0, x1, y1), radius=p['r'] * k, fill=color_phone)
    s = SCREEN_INSET
    sx0, sy0, sx1, sy1 = x0 + s['side'] * k, y0 + s['top'] * k, x1 - s['side'] * k, y1 - s['bottom'] * k
    draw.rounded_rectangle((sx0, sy0, sx1, sy1), radius=s['r'] * k, fill=color_screen)
    # Głośnik (kreska u góry).
    mx = (x0 + x1) / 2
    draw.rounded_rectangle((mx - 46 * k, y0 + 30 * k, mx + 46 * k, y0 + 50 * k), radius=10 * k, fill=color_screen)

    # Strzałka „instaluj” na ekranie: trzon, grot i tacka.
    acx = (sx0 + sx1) / 2
    top = sy0 + 70 * k
    shaft = 66 * k
    head_y = sy0 + 300 * k
    tip_y = head_y + 120 * k
    draw.rounded_rectangle((acx - shaft / 2, top, acx + shaft / 2, head_y + 20 * k), radius=shaft / 2, fill=color_arrow)
    head = 140 * k
    draw.polygon([(acx - head, head_y), (acx + head, head_y), (acx, tip_y)], fill=color_arrow)
    tray_y = tip_y + 70 * k
    tray_w = 210 * k
    t = 44 * k
    draw.rounded_rectangle((acx - tray_w / 2 - t / 2, tray_y - 70 * k, acx - tray_w / 2 + t / 2, tray_y + t / 2), radius=t / 2, fill=color_arrow)
    draw.rounded_rectangle((acx + tray_w / 2 - t / 2, tray_y - 70 * k, acx + tray_w / 2 + t / 2, tray_y + t / 2), radius=t / 2, fill=color_arrow)
    draw.rounded_rectangle((acx - tray_w / 2 - t / 2, tray_y - t / 2, acx + tray_w / 2 + t / 2, tray_y + t / 2), radius=t / 2, fill=color_arrow)


def full_icon(size, radius_ratio=0.22):
    """Ikona z tłem (zaokrąglony kwadrat z gradientem) — stara ikona Androida i Windows."""
    big = size * 4 if size < 512 else size
    img = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    mask = Image.new('L', (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=big * radius_ratio, fill=255)
    img.paste(_gradient(big), (0, 0), mask)
    _motif(ImageDraw.Draw(img), big, 0.86)
    return img.resize((size, size), Image.LANCZOS) if big != size else img


def adaptive_foreground(size):
    """Warstwa przednia ikony adaptacyjnej (108 dp, motyw w strefie bezpiecznej 66 dp)."""
    big = size * 4
    img = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    _motif(ImageDraw.Draw(img), big, 0.66)
    return img.resize((size, size), Image.LANCZOS)


def adaptive_background(size):
    return _gradient(size).convert('RGBA')


def monochrome(size):
    """Warstwa do ikon tematycznych Androida 13+: biały motyw, strzałka wycięta."""
    big = size * 4
    img = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    clear = (0, 0, 0, 0)
    _motif(ImageDraw.Draw(img), big, 0.66, color_screen=clear, color_arrow=WHITE)
    return img.resize((size, size), Image.LANCZOS)


def svg():
    """Ta sama geometria jako SVG (1024×1024)."""
    k = 1024 / 1000 * 0.86
    o = 512

    def pt(x, y):
        return (o + x * k, o + y * k)

    w = WAVES
    cx, cy = pt(w['cx'], w['cy'])
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024" role="img" aria-label="RemoteAppTester">',
        '<title>RemoteAppTester</title>',
        '<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">'
        f'<stop offset="0" stop-color="#{TOP[0]:02X}{TOP[1]:02X}{TOP[2]:02X}"/>'
        f'<stop offset="1" stop-color="#{BOTTOM[0]:02X}{BOTTOM[1]:02X}{BOTTOM[2]:02X}"/></linearGradient></defs>',
        '<rect width="1024" height="1024" rx="225" fill="url(#g)"/>',
        f'<circle cx="{cx:.1f}" cy="{cy:.1f}" r="{w["dot"] * k:.1f}" fill="#fff"/>',
    ]
    for radius in w['radii']:
        rr = (radius - w['stroke'] / 2) * k
        a0, a1 = math.radians(w['start']), math.radians(w['end'])
        x0, y0 = cx + rr * math.cos(a0), cy + rr * math.sin(a0)
        x1, y1 = cx + rr * math.cos(a1), cy + rr * math.sin(a1)
        parts.append(f'<path d="M{x0:.1f} {y0:.1f} A{rr:.1f} {rr:.1f} 0 0 1 {x1:.1f} {y1:.1f}" fill="none" stroke="#fff" '
                     f'stroke-width="{w["stroke"] * k:.1f}" stroke-linecap="round"/>')
    p = PHONE
    x0, y0 = pt(p['cx'] - p['w'] / 2, p['cy'] - p['h'] / 2)
    x1, y1 = pt(p['cx'] + p['w'] / 2, p['cy'] + p['h'] / 2)
    s = SCREEN_INSET
    sx0, sy0, sx1, sy1 = x0 + s['side'] * k, y0 + s['top'] * k, x1 - s['side'] * k, y1 - s['bottom'] * k
    mx = (x0 + x1) / 2
    parts += [
        f'<rect x="{x0:.1f}" y="{y0:.1f}" width="{x1 - x0:.1f}" height="{y1 - y0:.1f}" rx="{p["r"] * k:.1f}" fill="#fff"/>',
        f'<rect x="{sx0:.1f}" y="{sy0:.1f}" width="{sx1 - sx0:.1f}" height="{sy1 - sy0:.1f}" rx="{s["r"] * k:.1f}" fill="#172554"/>',
        f'<rect x="{mx - 46 * k:.1f}" y="{y0 + 30 * k:.1f}" width="{92 * k:.1f}" height="{20 * k:.1f}" rx="{10 * k:.1f}" fill="#172554"/>',
    ]
    acx = (sx0 + sx1) / 2
    top = sy0 + 70 * k
    head_y = sy0 + 300 * k
    tip_y = head_y + 120 * k
    head = 140 * k
    tray_y = tip_y + 70 * k
    tray_w = 210 * k
    mint = f'#{MINT[0]:02X}{MINT[1]:02X}{MINT[2]:02X}'
    parts += [
        f'<line x1="{acx:.1f}" y1="{top + 33 * k:.1f}" x2="{acx:.1f}" y2="{head_y:.1f}" stroke="{mint}" stroke-width="{66 * k:.1f}" stroke-linecap="round"/>',
        f'<path d="M{acx - head:.1f} {head_y:.1f} H{acx + head:.1f} L{acx:.1f} {tip_y:.1f} Z" fill="{mint}" />',
        f'<path d="M{acx - tray_w / 2:.1f} {tray_y - 48 * k:.1f} V{tray_y:.1f} H{acx + tray_w / 2:.1f} V{tray_y - 48 * k:.1f}" fill="none" stroke="{mint}" '
        f'stroke-width="{44 * k:.1f}" stroke-linecap="round" stroke-linejoin="round"/>',
        '</svg>',
    ]
    return '\n'.join(parts) + '\n'


def main():
    densities = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
    for name, factor in densities.items():
        folder = os.path.join(RES, f'mipmap-{name}')
        os.makedirs(folder, exist_ok=True)
        full_icon(round(48 * factor)).save(os.path.join(folder, 'ic_launcher.png'), optimize=True)
        layer = round(108 * factor)
        adaptive_foreground(layer).save(os.path.join(folder, 'ic_launcher_foreground.png'), optimize=True)
        adaptive_background(layer).save(os.path.join(folder, 'ic_launcher_background.png'), optimize=True)
        monochrome(layer).save(os.path.join(folder, 'ic_launcher_monochrome.png'), optimize=True)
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
    master = full_icon(1024)
    for target in ['desktop_app/windows/runner/resources/app_icon.ico', 'desktop_app/assets/tray_icon.ico']:
        master.save(os.path.join(ROOT, target), format='ICO', sizes=sizes)
    os.makedirs(os.path.join(ROOT, 'docs', 'assets'), exist_ok=True)
    master.resize((512, 512), Image.LANCZOS).save(os.path.join(ROOT, 'docs', 'assets', 'icon-512.png'), optimize=True)
    with open(os.path.join(ROOT, 'docs', 'assets', 'icon.svg'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(svg())
    print('Ikony gotowe.')


if __name__ == '__main__':
    main()
