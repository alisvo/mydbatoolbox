# Oracle performans

| Dosya | Ne işe yarar |
|---|---|
| [slow_or_hung_db_runbook.md](slow_or_hung_db_runbook.md) | "Veritabanı yavaş / takıldı" ilk müdahale runbook'u: lisans ayrımı, kilit zinciri, zamanı yiyen SQL, plan değişikliği, hanganalyze |
| [active_sessions.sql](active_sessions.sql) | Aktif oturumların neyi beklediği; başkasını bekleten boştaki oturumlar dahil |
| [blocking_tree.sql](blocking_tree.sql) | Kilit zinciri ağaç olarak; kök engelleyiciler ve hazır `CANCEL SQL` / `KILL SESSION` komutları |
| [top_sql_now.sql](top_sql_now.sql) | Lisans gerektirmeyen kısa süreli örnekleme: zaman hangi SQL'e ve beklemeye gidiyor |

Script'lerin kullanımı ve çıktılarının nasıl okunacağı runbook'ta anlatılıyor. Üçü de yalnızca ek lisans gerektirmeyen `V$` görünümlerini kullanır.
