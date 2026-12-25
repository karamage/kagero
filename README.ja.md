<div align="center">

# Kagero 陽炎

**Swift と Metal で書いた、Apple GPU 向けスペクトラル・パストレーサー**<br>
外部依存なし、Xcode 不要。`swift run` だけで動きます。

[Webサイト・ギャラリー](https://karamage.github.io/kagero/ja/) · [English](README.md) · [内部構造](docs/ARCHITECTURE.md)

![朝の渓流：透明な水と川底の石、苔とシダを Kagero でレンダリング](docs/images/river.jpg)

</div>

Kagero は RGB の3値ではなく、光の波長（360〜830 nm）そのものを追跡します。
ガラスが虹を生むのは屈折率が波長で変わるからで、金が黄色いのは実測した複素屈折率の結果です。
夕焼けの赤も、大気の散乱と吸収を波長ごとに計算して出しています。

| | |
|:--:|:--:|
| ![浸食された山と湖、65,000本の樹木と体積雲](docs/images/alps.jpg) `alps` | ![夕日を背にしたポピーとデイジーの草原](docs/images/meadow.jpg) `meadow` |
| ![夕暮れのコンクリートとガラスの住宅とプール](docs/images/villa.jpg) `villa` | ![石造りの回廊に差し込む太陽光](docs/images/cloister.jpg) `cloister` |
| ![グラス・氷・ウイスキー：ネストした誘電体（コードのみ）](docs/images/whisky.jpg) `whisky` — コードのみ | ![ブリリアントカットのダイヤモンドの分光（コードのみ）](docs/images/diamonds.jpg) `diamonds` — コードのみ |
| ![夕暮れの海：260万三角形とスペクトラル空（コードのみ）](docs/images/ocean.jpg) `ocean` — コードのみ | ![平原に影を落とす体積積雲（コードのみ）](docs/images/clouds.jpg) `clouds` — コードのみ |

すべての画像は 8 GPU コアの Apple M1 上で `kagero render <scene> -d` により出力したもので、レタッチは一切していません。
山は川の浸食を計算して作り、雲は立体のまま光を散乱させ、地面に影を落とします。
遠くの山は空気の層を通して青く霞み、葉は光を透かし、川底には水面越しの日差しが届きます。

## 使い方

macOS 14 以降の Apple Silicon Mac と Command Line Tools（`xcode-select --install`）が必要です。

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
.package(url: "https://github.com/karamage/kagero", branch: "main")
```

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

## 主な機能

- **光輸送** — ヒーロー波長スペクトラル・パストレーシング、MIS 付き直接光サンプリング（NEE）、Owen スクランブル Sobol' 列、優先度付きネスト誘電体、吸収・散乱媒質、体積フォグ、ランダムウォーク表面下散乱（SSS）
- **マテリアル** — 多重散乱補正付き異方性 GGX、金・銀・銅・アルミの実測光学定数、アッベ数による分散、薄膜干渉、クリアコート、シーン、エネルギー保存 Oren–Nayar（EON）、大理石・木目・コンクリート・タイルのプロシージャル模様
- **屋外と自然** — 地表に影を落とす体積積雲・巻雲、山の影を含む空気遠近法、河川浸食地形、透過する葉、川底まで透ける水、数百億三角形規模のインスタンス化
- **光源と空** — メッシュ光源、HDRI 重点サンプリング、レイリー・ミー・オゾン・多重散乱による物理スペクトラル空
- **カメラと現像** — 多角形絞り・口径食・アナモルフィックボケ、自動露出、AgX / ACES / Khronos Neutral トーンマップ、グレア、周辺減光、フィルム粒状、Rousselle らの結合非局所平均デノイザ
- **対応形式** — 読み込み：glTF/GLB（PBR 拡張対応）、OBJ、USD(Z)、PLY、STL、HDR、EXR / 書き出し：PNG（8/16 bit）、JPEG、TIFF、EXR

## 物理検証と性能

テストスイート（`scripts/test.sh`）は保存画像との差分ではなく、数値積分・ホワイトファーネス（白色炉）・ランベルト・ベールの法則などの物理的な正解と直接照合します。

Apple M1（8 GPU コア、1280×720、フル深度）での `kagero bench` 結果：

| シーン | サンプル/画素/秒 | 百万パス/秒 |
|:--|--:|--:|
| `clouds` | 27.2 | 25.1 |
| `ocean` | 19.2 | 17.7 |
| `cornell` | 7.9 | 7.3 |
| `diamonds` | 4.5 | 4.2 |
| `whisky` | 3.7 | 3.4 |
| `materials` | 2.3 | 2.1 |

全ギャラリー、詳細な既知の制限、参考文献は [日本語 Web サイト](https://karamage.github.io/kagero/ja/) および [英語版 README](README.md) をご覧ください。

ライセンスは MIT です。
