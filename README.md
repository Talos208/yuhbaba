# yuhbaba — ファンタジーキャラ名生成ローカルLLM実験プロジェクト

キャラクター設定から自然なファンタジーキャラ名の一覧（名前のみ5件）を生成する軽量ローカルLLMを、LoRAファインチューニングで作る実験リポジトリです。

## 構成・役割分担

- **学習**：Google Colab 無料枠（T4 GPU / VRAM 15GB）＋ Unsloth（16-bit LoRA）
- **推論**：ローカルPC（Ryzen 7 / RAM 32GB）＋ **llama.cpp**（GGUF `Q4_K_M`）
- **Phase 1 モデル**：`unsloth/Qwen3.5-0.8B`（まず極小モデル＆20件で1周回して感覚を掴む）
- **Phase 2 本命候補**：`unsloth/Qwen3.5-4B` / `unsloth/gemma-4-E4B-it`

---

## ファイル構成

```text
yuhbaba/
├── README.md                                  # 本ファイル（手順書）
├── data/
│   ├── train_tiny.jsonl                       # Phase 1 用 学習データ（20件・名前のみ5件形式）
│   └── eval_prompts.json                      # 学習前後の比較用 固定テストお題（5件）
├── notebooks/
│   └── phase1_qwen35_08b_colab.ipynb          # Colab用：学習〜ビフォーアフター比較〜GGUF出力
├── scripts/
│   └── run_local.ps1                          # Windows + llama.cpp でローカル推論するラッパー
└── docs/
    └── experiment_log.md                      # 実験結果メモ
```

---

## Phase 1 クイックスタート（1周回して感覚を掴む）

### Step 1. Google Colab で学習＆GGUF書き出し

1. [Google Colab](https://colab.research.google.com/) を開き、`notebooks/phase1_qwen35_08b_colab.ipynb` をアップロードします。
2. メニューの **ランタイム → ランタイムのタイプを変更 → T4 GPU** を選択します。
3. ノートブックの指示に従って `data/train_tiny.jsonl` と `data/eval_prompts.json` をアップロードし、上から順に実行します。
4. 学習前後（ビフォー／アフター）の出力差を観察し、末尾のセルで書き出された GGUF ファイル（`*.gguf`）をダウンロードします。
5. ダウンロードした GGUF ファイルを `models/` フォルダ（例：`models/yuhbaba-qwen35-08b-q4_k_m.gguf`）に置きます。

> **おすすめの追加実験（感覚を掴むコツ）**
> 1周目が終わったら、ノートブック内の `NUM_TRAIN_EPOCHS` を `3` → `15` に変えて再実行してみてください。
> 学習データの名前を丸暗記して同じ名前ばかり出る「過学習」の挙動を実際に体感できます。

---

### Step 2. ローカルPC（Windows）に llama.cpp を用意する

winget を使うのが一番手軽です（または [llama.cpp Releases](https://github.com/ggml-org/llama.cpp/releases) から Windows CPU版バイナリを展開）。

```powershell
winget install ggml.llamacpp
```

導入後、新しいターミナルで `llama-cli --version` が通ればOKです。

---

### Step 3. ローカルで動かして確認する

`scripts/run_local.ps1` を使うと、学習時と同じシステムプロンプト・`enable_thinking: false` 設定でそのまま試せます。

```powershell
# 単発で試す
.\scripts\run_local.ps1 -ModelPath ".\models\yuhbaba-qwen35-08b-q4_k_m.gguf" -Setting "辺境の村で薬草を摘む物静かなエルフの少女、緑の瞳"

# 固定テストお題（eval_prompts.json）の5件を一括で試す
.\scripts\run_local.ps1 -ModelPath ".\models\yuhbaba-qwen35-08b-q4_k_m.gguf" -EvalAll
```

直接 `llama-cli` を叩く場合のコマンド例：

```powershell
llama-cli `
  -m .\models\yuhbaba-qwen35-08b-q4_k_m.gguf `
  --ctx-size 1024 `
  --temp 0.8 --top-p 0.95 --top-k 20 --min-p 0.0 `
  --repeat-penalty 1.1 `
  --chat-template-kwargs "{\"enable_thinking\":false}" `
  --reasoning-budget 0 `
  -sys "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を5つ、番号付きリストで名前のみ出力してください。余計な説明や読み仮名は書かないでください。" `
  -p "設定：辺境の村で薬草を摘む物静かなエルフの少女、緑の瞳" `
  --single-turn
```

---

## ロードマップ

- [x] **Phase 0**：最小構成・仮データ・Colabノートブック・ローカル実行スクリプト整備
- [ ] **Phase 1**：`Qwen3.5-0.8B` × 20件で1周完走（ビフォー/アフター比較、過学習実験、llama.cpp 実行）
- [ ] **Phase 2**：手作りの理想データ20〜30件を作成 → 100〜200件へ拡張 → `Qwen3.5-4B` へスケールアップ
- [ ] **Phase 3**：命名の自然さチューニング、条件指定（短め・和風・貴族風など）の追加
