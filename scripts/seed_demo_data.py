#!/usr/bin/env python3
"""往截图专用的隔离 HOME 里塞一份示例剪贴板历史。

被 scripts/capture_screenshots.sh 调用。只写临时目录，不碰真实数据。
表结构与 MyClip/Services/ClipboardStore.swift 的 migrate() 保持一致。
"""
import hashlib
import os
import shutil
import sqlite3
import sys
import uuid
from datetime import datetime, timedelta

home = sys.argv[1]                  # QUORK_DATA_DIR：截图专用的数据目录
icon_png = sys.argv[2] if len(sys.argv) > 2 else None

support = home                      # 直接就是 QUORK_DATA_DIR 指向的目录
data_dir = os.path.join(support, "data")
os.makedirs(data_dir, exist_ok=True)
db_path = os.path.join(support, "myclip.sqlite")

db = sqlite3.connect(db_path)
db.executescript("""
CREATE TABLE IF NOT EXISTS items (
    id TEXT PRIMARY KEY, content TEXT NOT NULL, type TEXT NOT NULL,
    timestamp DATETIME NOT NULL, data_path TEXT, preview TEXT NOT NULL DEFAULT '',
    is_favorite BOOLEAN NOT NULL DEFAULT 0, hash TEXT NOT NULL,
    app_source TEXT, rtf_data BLOB);
CREATE TABLE IF NOT EXISTS snippets (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL,
    category TEXT, sort_index INTEGER NOT NULL DEFAULT 0,
    created_at DATETIME NOT NULL);
CREATE INDEX IF NOT EXISTS idx_items_timestamp ON items(timestamp);
CREATE INDEX IF NOT EXISTS idx_items_type ON items(type);
CREATE INDEX IF NOT EXISTS idx_items_hash ON items(hash);
CREATE INDEX IF NOT EXISTS idx_items_fav_time ON items(is_favorite DESC, timestamp DESC);
""")

# GRDB 的 Date 以「秒级 Unix 时间戳」或 "yyyy-MM-dd HH:mm:ss" 存储，这里用后者
def ts(minutes_ago):
    return (datetime.now() - timedelta(minutes=minutes_ago)).strftime("%Y-%m-%d %H:%M:%S")

# (类型, 内容, 预览, 来源 App, 收藏, 几分钟前)
rows = [
    ("image", "", "截图 1920x1080", "com.apple.Safari", 0, 2),
    ("link", "https://developer.apple.com/documentation/appkit/nspasteboard",
     "https://developer.apple.com/documentation/appkit/nspasteboard", "com.apple.Safari", 0, 5),
    ("code", "let pb = NSPasteboard.general\npb.clearContents()\npb.setString(text, forType: .string)",
     "let pb = NSPasteboard.general", "com.apple.dt.Xcode", 1, 8),
    ("text", "会议改到周四下午三点，地点换成 12 层的小会议室，记得提前十分钟到。",
     "会议改到周四下午三点，地点换成 12 层的小会议室，记得提前十分钟到。",
     "com.tencent.xinWeChat", 0, 12),
    ("file", os.path.join(home, "Downloads", "2026 年度总结.pdf"),
     "2026 年度总结.pdf", "com.apple.finder", 0, 18),
    ("text", "上海市浦东新区世纪大道 100 号环球金融中心 42 层，收件人：吴佳玉，13800138000",
     "上海市浦东新区世纪大道 100 号环球金融中心 42 层，收件人：吴佳玉，13800138000",
     "com.apple.Notes", 1, 25),
    ("code", "git rebase -i HEAD~3", "git rebase -i HEAD~3", "com.googlecode.iterm2", 0, 31),
    ("link", "https://github.com/W-Abel-jia/Quork", "https://github.com/W-Abel-jia/Quork",
     "com.google.Chrome", 0, 44),
    ("text", "麻烦帮我看下这个接口返回的 status 字段，联调环境一直是 500。",
     "麻烦帮我看下这个接口返回的 status 字段，联调环境一直是 500。",
     "com.tencent.WeWorkMac", 0, 58),
    ("text", "npm run build && npm run preview", "npm run build && npm run preview",
     "com.microsoft.VSCode", 0, 72),
]

# 图片记录需要一个真实文件，直接复用 App 图标当示例截图
image_path = None
if icon_png and os.path.exists(icon_png):
    image_path = os.path.join(data_dir, f"{uuid.uuid4()}.png")
    shutil.copy(icon_png, image_path)

for type_, content, preview, app_source, fav, minutes in rows:
    path = image_path if type_ == "image" else None
    body = content or (path or "")
    db.execute(
        "INSERT INTO items (id, content, type, timestamp, data_path, preview, is_favorite, hash, app_source)"
        " VALUES (?,?,?,?,?,?,?,?,?)",
        (str(uuid.uuid4()), body, type_, ts(minutes), path, preview, fav,
         hashlib.sha256(body.encode()).hexdigest(), app_source))

snippets = [
    ("邮箱地址", "wujiayu@example.com"),
    ("收货地址", "上海市浦东新区世纪大道 100 号 42 层，吴佳玉，13800138000"),
    ("会议邀请", "你好，方便的话我们约今天下午 3 点过一下这个需求？会议链接稍后发你。"),
    ("发票信息", "公司名称：某某科技有限公司\n税号：91310000MA1K35XXXX"),
    ("面试反馈", "感谢你抽时间参加面试。综合考虑后我们决定先推进其他候选人，祝一切顺利。"),
]
for index, (title, content) in enumerate(snippets):
    db.execute(
        "INSERT INTO snippets (id, title, content, category, sort_index, created_at)"
        " VALUES (?,?,?,?,?,?)",
        (str(uuid.uuid4()), title, content, None, index, ts(1000)))

db.commit()
db.close()

print(f"    示例数据已写入 {db_path}（{len(rows)} 条历史 / {len(snippets)} 条模板）")
