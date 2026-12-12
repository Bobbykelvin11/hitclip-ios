"""Draws the HitClip app icon (a 9:16 clip frame with a lightning bolt) -> AppIcon-1024.png."""
import os
from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(__file__), "..", "HitClip", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
S = 2048
top, bot = (255, 45, 85), (255, 150, 30)
grad = Image.linear_gradient("L").resize((S, S))
img = Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), grad).convert("RGBA")
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse([S * .1, -S * .15, S * .9, S * .5], fill=(255, 255, 255, 80))
img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(220)))

# 9:16 phone-shaped clip frame
w, h = S * .40, S * .40 * 16 / 9
x0, y0 = (S - w) / 2, (S - h) / 2
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([x0 + 20, y0 + 40, x0 + w + 20, y0 + h + 40], int(S * .06), fill=(60, 0, 20, 140))
img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(50)))
d = ImageDraw.Draw(img)
d.rounded_rectangle([x0, y0, x0 + w, y0 + h], int(S * .06), fill=(255, 255, 255, 255))
# progress bar
d.rounded_rectangle([x0 + w * .1, y0 + h * .06, x0 + w * .9, y0 + h * .06 + 26], 13, fill=(255, 200, 210, 255))
d.rounded_rectangle([x0 + w * .1, y0 + h * .06, x0 + w * .6, y0 + h * .06 + 26], 13, fill=(255, 45, 85, 255))
# lightning bolt
cx, cy = S / 2, S / 2
bolt = [(cx + w * .10, cy - h * .30), (cx - w * .22, cy + h * .04), (cx - w * .01, cy + h * .04),
        (cx - w * .10, cy + h * .30), (cx + w * .22, cy - h * .05), (cx + w * .01, cy - h * .05)]
d.polygon(bolt, fill=(255, 45, 85, 255))
# caption bar
d.rounded_rectangle([x0 + w * .16, y0 + h * .80, x0 + w * .84, y0 + h * .80 + 60], 30, fill=(20, 20, 20, 255))
d.rounded_rectangle([x0 + w * .40, y0 + h * .80 + 14, x0 + w * .62, y0 + h * .80 + 46], 16, fill=(255, 225, 26, 255))
img = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG")
print("wrote", OUT)
