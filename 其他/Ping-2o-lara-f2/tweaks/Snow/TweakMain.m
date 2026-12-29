#import "../TweakABI.h"

// Original 48 x 48 transparent sprite from Snow (b0ce531).
static const char flake[] =
    "iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAYAAABXAvmHAAAEsUlEQVR42t2aXWtUVxSGbaKTyeQ7k3QSTWKMiVGT"
    "GEE0TU2RSUBCqgZb2yRiwQQ7In5U0AQtUlv1wooaibQErPgBiqVQFETwUuqNxav+gv6I3qfvgWeXld2JmaERe87F"
    "w8zss/ba79p7rTVnPpbNzc0tCzNL6ew9Q8ECWJv/RQBWcCEshxUebtzZFSxFMP9FeIERHAiMiSIRF8WQAPc6jk3M"
    "BGWDeesBOOHLERE3QktEqSgT5aLCo5xrpdgmTFAxfOYdSL7iC1msGCGBqEpRJapFUtSIWvG+Ry3XkthWMbccX8X4"
    "LswniFzFu10vYvcqEJMSdaIeVopVokE0iiZoZGwVNs6+Dh81+CxhDXcaSxKAL76SHQ0ENYsWsZZH97xNrPNoy2LX"
    "go8GfFbmG0Q+4hNGfBOCOkS32CS6RCdsYnwzOBt3vcvYdOCryQSRyDWIXHM+Qa7WkAatCOgRfdDL62089nr419y8"
    "Hny14ruGtRK51ESuBVtO8dVz5BsR0y+GxC4xKAZEGgY87Pggc4bwsQ2fzayRZM1FC/tNrXIFDsroGimKsY2j346A"
    "EXFAjIm9CAvYLfbAbjO+F9sDzB3CVze+G1mrmrWL0ZK1xS6W96W0O1e0a9mpLWKHGBbj4hhMiFHxOeJGYYSxUWyc"
    "/Tg+duBzI2u4oq5Cw4L1sFjeV9C/g9xcI9azUx9w9J+IjDgrzotJcRhh44idMK8PY3OeORl89OOzmzXWsGYtGhas"
    "h4V2P25SJ8jJ1bTCoNi2io/ETvEpIr4RN8RVhAW7e9TstHt+FpsbzMngYyc+t7LGOtasN6kUz3YKb9p92+9baXdb"
    "yNcB8vkzcUicE7PivphGaLDTUzDJ2DQ2s8w5hI9d+NzOGh2s2eC11n+dgh+A2/1Ss/vNHOtm2l+awguOfr/4EpE/"
    "iCfiZ3GFNLFc4doTbKeYux9fQ/juZa31pitVo8mdQtYAbOdxue92v9NLnWEK8qA4Ik6J78Vj8Zu4Ky573OXaY2xP"
    "Mfcgvoa9VOo0p+BqwXakeQHY9Cmh+uvIw3az+0GxfSz2iS/I4RPs5nfitngtXoibpMw0z19w7Ta2U8zN4GsfvvvN"
    "KbSjoQ5NJX4aZUufMt5IVnKv4nK/z+z+GN0lKM7T5PNFcV08FX+Kh+JHeMjYU2wuMuc0Pibw6U6hz9RCC1qSXjHP"
    "C8CljyveFPcm7aZtprPs/lfijPiWNLlOgf7Bbv8ErxmbxeYyc87gwz+FtGmr7WhJmWL+J41sADEKJWnud7q4V/HF"
    "B8V3nO4S7OQl2uMMIu+Jv3i0z2exucqcc/g4jk8/iB40uPukJBpjfgCFvNuVUTBB3m2gmNLcCoyxyEnxtbhAMV6j"
    "r8+QLrfEHfFIPINHjN3CZoY51/BxAZ8nWWOMNdNo2ICmWjQWoXleAHEqPUXeBZF/yI3XCMc8yc7dZEd/Fc/pLq/E"
    "7+Iluf5A/AIPGHuJzSvmPMfHPXxeYo0Maw6ioQtNKTTGIxlAqFMo9EUc+jYa+jey0N9KhP5mLhK306H/QBP6j5SR"
    "+FAf+q9VIvHFVui/WozEl7uR+Ho9Ej9wROInpkj8yBeJn1kj8UN3ZP5qEJk/e7xz/ga6gXiZPM1BvAAAAABJRU5E"
    "rkJggg==";

LaraSnow LaraSnowEffect(double flakes, double speed, uint32_t rgb) {
    // Scale time as a unit to preserve density and travel distance at every
    // speed. The catalog defaults give the original 2 births/s and 13s life.
    return (LaraSnow){
        .flakePNGBase64 = flake,
        .birthRate = 2 * (flakes / 85) * speed,
        .lifetime = 13 / speed, .lifetimeRange = 4 / speed,
        .alphaSpeed = -0.025 * speed, .spinRange = 2.5 * speed,
        .velocity = 35 * speed, .velocityRange = 25 * speed,
        .acceleration = 18 * speed * speed,
        .red = (rgb >> 16 & 255) / 255.0,
        .green = (rgb >> 8 & 255) / 255.0,
        .blue = (rgb & 255) / 255.0
    };
}
