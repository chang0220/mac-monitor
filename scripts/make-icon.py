#!/usr/bin/python3
# 画 App 图标。用法：make-icon.py <方案 A|B|C> <输出.png> [边长，默认 1024]
#          make-icon.py sheet <输出.png>   画三个方案的对比图（大图 + 程序坞大小的小图，浅色 / 深色背景各一排）
# 图标内容取自 App 自己的界面：任务管理器式的利用率曲线图（边框、网格、带填充的折线），颜色用 Theme.swift 里的同一组。
# 形状是 macOS 图标惯用的圆角方块：1024 画布里 824 见方、圆角 185（苹果图标模板的尺寸）。
import sys, Quartz as Q
from Foundation import NSURL

def rgb(h, a=1.0): return (((h >> 16) & 255) / 255, ((h >> 8) & 255) / 255, (h & 255) / 255, a)
def mix(a, b, t): return tuple(a[i] + (b[i] - a[i]) * t for i in range(3)) + (1.0,)

CURVE = [.18, .22, .2, .3, .26, .34, .55, .48, .62, .45, .4, .52, .7, .58, .5, .44, .6, .66, .5, .42]

def plot(c, x, y, w, h, color, back, data, lw, grid=(4, 3), border=True):
    Q.CGContextSetRGBFillColor(c, *mix(back, color, .07)); Q.CGContextFillRect(c, Q.CGRectMake(x, y, w, h))
    pts = [(x + w * i / (len(data) - 1), y + h * v) for i, v in enumerate(data)]
    Q.CGContextSaveGState(c); Q.CGContextClipToRect(c, Q.CGRectMake(x, y, w, h))
    Q.CGContextBeginPath(c); Q.CGContextMoveToPoint(c, x, y)
    for p in pts: Q.CGContextAddLineToPoint(c, *p)
    Q.CGContextAddLineToPoint(c, x + w, y); Q.CGContextClosePath(c)
    Q.CGContextSetRGBFillColor(c, *mix(back, color, .24)); Q.CGContextFillPath(c)
    Q.CGContextSetRGBFillColor(c, *mix(back, color, .26))
    for i in range(1, grid[0]): Q.CGContextFillRect(c, Q.CGRectMake(x + w * i / grid[0] - lw * .2, y, lw * .4, h))
    for i in range(1, grid[1]): Q.CGContextFillRect(c, Q.CGRectMake(x, y + h * i / grid[1] - lw * .2, w, lw * .4))
    Q.CGContextBeginPath(c); Q.CGContextMoveToPoint(c, *pts[0])
    for p in pts[1:]: Q.CGContextAddLineToPoint(c, *p)
    Q.CGContextSetRGBStrokeColor(c, *color); Q.CGContextSetLineWidth(c, lw); Q.CGContextSetLineJoin(c, Q.kCGLineJoinRound); Q.CGContextStrokePath(c)
    Q.CGContextRestoreGState(c)
    if border:
        Q.CGContextSetRGBStrokeColor(c, *color); Q.CGContextSetLineWidth(c, lw * .6)
        Q.CGContextStrokeRect(c, Q.CGRectMake(x, y, w, h))

def icon(c, variant, ox, oy, size):
    s = size / 1024.0
    Q.CGContextSaveGState(c); Q.CGContextTranslateCTM(c, ox, oy); Q.CGContextScaleCTM(c, s, s)
    body = Q.CGRectMake(100, 100, 824, 824)
    path = Q.CGPathCreateWithRoundedRect(body, 185, 185, None)
    dark = variant in ('A', 'C')
    back = rgb(0x202020) if dark else rgb(0xf3f3f3)
    Q.CGContextAddPath(c, path); Q.CGContextSetRGBFillColor(c, *back); Q.CGContextFillPath(c)
    # 细描边：深色图标放在深色背景（深色模式的程序坞）上不至于糊成一片，浅色图标在白底上同理。
    Q.CGContextAddPath(c, path); Q.CGContextSetRGBStrokeColor(c, *rgb(0x4a4a4a if dark else 0xd0d0d0)); Q.CGContextSetLineWidth(c, 6); Q.CGContextStrokePath(c)
    Q.CGContextSaveGState(c); Q.CGContextAddPath(c, path); Q.CGContextClip(c)
    if variant in ('A', 'B'):
        color = rgb(0x4aa8e0) if dark else rgb(0x117dbb)
        plot(c, 230, 260, 564, 504, color, back, CURVE, 26)
    else:
        cols = [rgb(0x4aa8e0), rgb(0xb86ad6), rgb(0x74c043), rgb(0xd98236)]
        datas = [CURVE[:10], [.62, .62, .63, .66, .66, .7, .7, .72, .72, .73], [.05, .1, .6, .2, .08, .05, .45, .1, .05, .3], [.1, .5, .12, .08, .55, .1, .08, .6, .15, .1]]
        for i in range(4):
            plot(c, 222 + (i % 2) * 300, 522 - (i // 2) * 300, 280, 280, cols[i], back, datas[i], 20, grid=(2, 2))
    Q.CGContextRestoreGState(c); Q.CGContextRestoreGState(c)

def save(c, path):
    img = Q.CGBitmapContextCreateImage(c)
    d = Q.CGImageDestinationCreateWithURL(NSURL.fileURLWithPath_(path), 'public.png', 1, None)
    Q.CGImageDestinationAddImage(d, img, None); Q.CGImageDestinationFinalize(d)

def ctx(w, h): return Q.CGBitmapContextCreate(None, w, h, 8, 0, Q.CGColorSpaceCreateWithName(Q.kCGColorSpaceSRGB), Q.kCGImageAlphaPremultipliedLast)

if sys.argv[1] == 'sheet':
    W, H = 1500, 900
    c = ctx(W, H)
    Q.CGContextSetRGBFillColor(c, *rgb(0xe8e8e8)); Q.CGContextFillRect(c, Q.CGRectMake(0, 300, W, 600))
    Q.CGContextSetRGBFillColor(c, *rgb(0x2a2a2a)); Q.CGContextFillRect(c, Q.CGRectMake(0, 0, W, 150))
    Q.CGContextSetRGBFillColor(c, *rgb(0xf6f6f6)); Q.CGContextFillRect(c, Q.CGRectMake(0, 150, W, 150))
    for i, v in enumerate('ABC'):
        icon(c, v, 50 + i * 500, 400, 400)
        for j, sz in enumerate((128, 64, 32)):
            icon(c, v, 110 + i * 500 + j * 150, 160 + (128 - sz) / 2, sz)
            icon(c, v, 110 + i * 500 + j * 150, 10 + (128 - sz) / 2, sz)
    save(c, sys.argv[2])
else:
    n = int(sys.argv[3]) if len(sys.argv) > 3 else 1024
    c = ctx(n, n); icon(c, sys.argv[1], 0, 0, n); save(c, sys.argv[2])
