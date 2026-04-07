# 貼到 Flask 專案（與 app = Flask(__name__) 同檔或 import）— 網頁版必須允許跨來源。
#
# 方式 A（建議）:
#   pip install flask-cors
#   from flask_cors import CORS
#   CORS(app, resources={r"/*": {"origins": "*"}})
#
# 方式 B（不依賴 flask-cors）:
#   @app.after_request
#   def _cors(response):
#       response.headers["Access-Control-Allow-Origin"] = "*"
#       response.headers["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS"
#       response.headers["Access-Control-Allow-Headers"] = "*"
#       return response
#
#   @app.route("/recommend", methods=["OPTIONS"])
#   def recommend_options():
#       return ("", 204)
