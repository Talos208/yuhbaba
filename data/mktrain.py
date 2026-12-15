import json
import sys

# 指定されたファイルを開く
with open(sys.argv[1], "r", encoding="utf-8") as f:
    # 1行ごと取り出し
    for line in f:
        if not line.strip():
            continue
        # jsonとしてパース。キーは"name","settings","world"
        data = json.loads(line)
        settings = data["setting"]
        world = data["world"]
        name = data["name"]
        msgs = []
        msgs.append({"role": "system", "content": "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を、名前のみ出力してください。余計な説明や読み仮名は書かないでください。"})
        msgs.append({"role": "user", "content": f"キャラ設定：{settings}"})
        msgs.append({"role": "user", "content": f"世界設定：{world}"})
        msgs.append({"role": "assistant", "content": name})
        print({"message":msgs})
