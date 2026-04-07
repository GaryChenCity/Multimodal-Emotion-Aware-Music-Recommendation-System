import sqlite3

# 1. Link to SQLite database
conn = sqlite3.connect('music.db')
cursor = conn.cursor()

# 2. Create table (add cover_url field)
cursor.execute('DROP TABLE IF EXISTS tracks')
cursor.execute('''
    CREATE TABLE tracks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        valence REAL NOT NULL,
        arousal REAL NOT NULL,
        cover_url TEXT NOT NULL,
        preview_url TEXT NOT NULL
    )
''')

# 3. Emotion coordinates for 16 tracks (Russell circumplex: valence pleasantness 0→1, arousal activation 0→1)
#    Manually labelled from each song’s representative moods; /recommend uses Euclidean distance to the user point.
SONG_PROFILES = [
    # title, valence, arousal, 代表心情（僅註解說明）
    ("留痕", 0.24, 0.80, "憤慨、掙扎、執着"),
    ("煉獄輪迴錄", 0.30, 0.56, "迷惘、無奈、質疑"),
    ("不要再叫RAPPER唱情歌", 0.92, 0.64, "傾心、愛意、甜蜜"),
    ("最難理解的副歌", 0.72, 0.44, "猶豫、愛意、溫柔"),
    ("Mysterious Scorpio", 0.86, 0.48, "傾心、愛意、溫柔"),
    ("Don't Go", 0.26, 0.74, "後悔、掙扎、不捨"),
    ("隨年細個變大個", 0.70, 0.36, "懷念、感動、溫柔"),
    ("Echo", 0.22, 0.58, "後悔、掙扎、悲傷"),
    ("If It's A Secret", 0.40, 0.66, "暗戀、苦澀、掙扎"),
    ("追女秘笈", 0.84, 0.90, "期待、搞笑、跳動"),
    ("異常狀態：錯", 0.23, 0.60, "後悔、掙扎、悲傷"),
    ("獨醉華爾滋", 0.36, 0.44, "孤寂、迷醉、釋懷"),
    ("靈魂協調", 0.18, 0.34, "麻木、迷惘、痛"),
    ("乎你聽", 0.34, 0.52, "不捨、後悔、思念親人"),
    ("BACK", 0.25, 0.78, "憤慨、掙扎、執着"),
    ("夢塵世", 0.58, 0.38, "看透、灑脫、感慨"),
]

# 4. Write songs to database
for i, (title, valence, arousal, _moods) in enumerate(SONG_PROFILES):
    valence = round(float(valence), 2)
    arousal = round(float(arousal), 2)
    cover_path = f"/static/covers/{i+1}.jpg"
    preview_path = f"/static/audio/{i+1}.mp3"

    cursor.execute(
        """
        INSERT INTO tracks (title, artist, valence, arousal, cover_url, preview_url)
        VALUES (?, ?, ?, ?, ?, ?)
        """,
        (title, "TripleWood", valence, arousal, cover_path, preview_path),
    )

# 5. Save changes
conn.commit()
print(
    f"✅ Successfully updated music.db! {len(SONG_PROFILES)} songs written "
    f"(cover + preview paths: /static/covers/1..N.jpg, /static/audio/1..N.mp3)."
)

# 6. Print the first song
cursor.execute('SELECT * FROM tracks LIMIT 1')
print("Example of the first song:", cursor.fetchall())

# 7. Close the connection
conn.close()