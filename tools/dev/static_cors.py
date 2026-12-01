"""本機靜態檔伺服器，回應帶 Access-Control-Allow-Origin（給瀏覽器實測用：編輯頁在 localhost:5174，從這裡 fetch 測試檔再放進對話窗）。

只綁 127.0.0.1。用法：python tools/dev/static_cors.py <埠> <資料夾>
（.claude/launch.json 的 data-test-images：提供 data/測試影像，不進版控的資料夾）
"""
import functools
import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header('Access-Control-Allow-Origin', '*')
        super().end_headers()


if __name__ == '__main__':
    port, root = int(sys.argv[1]), sys.argv[2]
    http.server.ThreadingHTTPServer(('127.0.0.1', port), functools.partial(Handler, directory=root)).serve_forever()
