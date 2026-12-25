<div align="center">

# Kagero 陽炎

**Swift と Metal で書いた、Apple GPU 向けスペクトラル・パストレーサー**<br>
外部依存なし、Xcode 不要。`swift run` だけで動きます。

[English](README.md) · [内部構造](docs/ARCHITECTURE.md)

![朝の渓流](docs/images/river.jpg)

</div>

Kagero は RGB の3値ではなく、光の波長そのものを追跡します。
ガラスが虹を生むのは屈折率が波長で変わるからで、金が黄色いのは実測した屈折率の結果です。
夕焼けの赤も、大気の散乱と吸収を波長ごとに計算して出しています。

| | |
|:--:|:--:|
| ![浸食された山と湖](docs/images/alps.jpg) `alps` | ![草原](docs/images/meadow.jpg) `meadow` |
| ![住宅](docs/images/villa.jpg) `villa` | ![回廊](docs/images/cloister.jpg) `cloister` |

山は川の浸食を計算して作り、雲は立体のまま光を散乱させ、地面に影を落とします。
遠くの山は空気の層を通して青く霞み、葉は光を透かし、川底には水面越しの日差しが届きます。

## 使い方

macOS 14 以降の Apple silicon Mac と Command Line Tools が必要です。

```sh
swift run -c release KageroViewer ocean          # 対話的に見る
swift run -c release kagero render whisky -d     # renders/whisky.png に書き出す
swift run -c release kagero render model.glb --hdri studio.hdr --fstop 2.8 -n 512 -d
```

内蔵シーンの一覧は `kagero list` で表示します。
`[assets]` の付いたシーンは [Poly Haven](https://polyhaven.com) の CC0 素材を使うので、最初に一度 `scripts/fetch_assets.py` を実行してください。

ビューアの操作は次のとおりです。

| 操作 | 動作 |
|---|---|
| ドラッグ | 視点を回す |
| Shift + ドラッグ | 平行移動 |
| スクロール | 前後に移動 |
| クリック | その場所にピントを合わせる |
| モデルをドロップ | ファイルを開く |

## ライブラリとして使う

```swift
import Kagero

let scene = Scene {
    Camera(from: Vec3(0, 1.2, 4), lookingAt: Vec3(0, 0.5, 0), focalLength: 50, fStop: 1.4)
    Environment.sky(Sky(sunElevation: 12, turbidity: 2))
    Object(.plane(width: 20, depth: 20), .matte(.gray(0.4)))
    Object(.sphere(radius: 0.5), .glass(abbe: 35)).position(0, 0.5, 0)
}

let renderer = try Renderer(settings: RenderSettings(width: 1920, height: 1080))
try renderer.load(scene)
try renderer.render(samples: 512)
try renderer.write(to: URL(fileURLWithPath: "out.png"), denoise: true)
```

機能の一覧、正しさの検証方法、性能、既知の制限は [英語版 README](README.md) にまとめています。

ライセンスは MIT です。
