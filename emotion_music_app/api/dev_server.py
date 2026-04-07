#!/usr/bin/env python3
"""
本機測試用 API（與 Flutter 預設埠 8765 一致）。
若瀏覽器開 http://127.0.0.1:8765/recommend?valence=0.5&arousal=0.5 看不到 JSON，
代表這支程式沒在跑，或你真正的 Flask 用了別的埠。

執行：
  cd 專案根目錄
  pip install flask flask-cors
  python3 api/dev_server.py

正式專案請改為啟動你自己的 Flask，並保持 host=0.0.0.0、port=8765（或改 main.dart 的 serverPort）。
"""
from flask import Flask, jsonify, request
from flask_cors import CORS

app = Flask(__name__)
CORS(app, resources={r"/*": {"origins": "*"}})


@app.route("/recommend")
def recommend():
    _ = request.args.get("valence", "0.5")
    _ = request.args.get("arousal", "0.5")
    return jsonify(
        {
            "recommendations": [
                {
                    "title": "測試歌曲",
                    "artist": "測試歌手",
                    "cover_url": "https://picsum.photos/seed/tw/120/120",
                    "distance": 0.0,
                }
            ]
        }
    )


if __name__ == "__main__":
    print("Listening on http://127.0.0.1:8765  (also http://0.0.0.0:8765)")
    app.run(host="0.0.0.0", port=8765, debug=True)
