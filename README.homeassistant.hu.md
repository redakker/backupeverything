# BackupEverything monitorozása MQTT-vel és Home Assistanttal

[English](README.homeassistant.md) · [Telepítés](README.hu.md) · [Működő példa](examples/home-assistant/)

A mentőprogram akkor is gyűjti a statisztikát, ha nincs MQTT-brokered. Ha bekapcsolod a monitorozást, az ütemező mellett futó folyamat a statisztika, az állapotjelentések és a fájlrendszer adatai alapján MQTT-üzeneteket küld. Ezeket a Home Assistant automatikusan fel tudja venni szenzorként. A mentéshez sem MQTT, sem Home Assistant nem kell. A szolgáltatás nem nyit hálózati portot, nem iratkozik fel topicokra, és nem fogad parancsokat.

## Gyors beállítás

```yaml
mqtt:
  enabled: true
  host: mqtt.example.net
  tls:
    enabled: true
  username_env: BACKUP_MQTT_USERNAME
  password_env: BACKUP_MQTT_PASSWORD
  topic: backup/homelab
  monitoring:
    enabled: true
    instance_id: homelab
    heartbeat_interval: 60
  homeassistant:
    enabled: true
    discovery_prefix: homeassistant
```

1. Először állítsd be a mentést, és ellenőrizd, hogy eléred-e a brokert. A fenti részt illeszd be a `config.yaml` fájlba, vagy a szerkesztőben válaszd a **4. MQTT settings** menüpontot. Ha csak MQTT-t használsz, hagyd ki a `homeassistant` részt. Alapból mindkét funkció ki van kapcsolva. A monitorozáshoz engedélyezd az MQTT-t, és adj meg egy példányazonosítót. A Discovery csak bekapcsolt monitorozással működik. Hibás opcionális beállításnál a program figyelmeztet, és kikapcsolja az érintett funkciót. Az eredeti MQTT-beállításokat továbbra is ellenőrzi.
2. Minden telepítésnek adj saját értesítési topicot és egyedi, tartós azonosítót. Az azonosító és az egyszintű Discovery prefix 1–63 karakter hosszú lehet. Angol betűket, számjegyeket, aláhúzást és kötőjelet használhatsz. Betűvel vagy számjeggyel kezdj. A heartbeat alapból 60 másodpercenként érkezik (10–3600 másodperc között állítható). A Discovery prefix alapértéke `homeassistant`.
3. Írd át a broker címét. A két megadott nevű változót add át a mentést végző konténernek, például a `services.backup` alatt az `env_file: .env` beállítással, ahogy a példában is láthatod. A fájlhoz csak az üzemeltető férjen hozzá. A Compose változóhelyettesítése önmagában nem adja át a változókat a konténernek. TLS esetén az alapértelmezett port 8883, a kliens ellenőrzi a tanúsítványt és a gépnevet. Saját CA esetén a `mqtt.tls.ca_file` mezőben add meg a hoston olvasható fájl útvonalát, és csatold csak olvasásra. A külön telepítési példa TLS nélkül, az 1883-as porton működik. Nem megbízható hálózaton még a hitelesítő adatok elküldése előtt kapcsold be a TLS-t.
4. Friss image-dzsel futtasd a `docker compose up -d --force-recreate backup` parancsot. Helyi buildnél add hozzá a `--build` kapcsolót. A Home Assistantban a **Beállítások → Eszközök és szolgáltatások → MQTT** alatt ugyanazt a brokert és prefixet használd, és engedélyezd a Discoveryt. Keresd a **BackupEverything homelab** eszközt. Újracsatlakozás után várd meg a következő heartbeatet. A [korábbi kézi konfiguráció](examples/home-assistant/home-assistant.yaml) külön is használható. Ha mindkét megoldást beállítod, azonos értelmű szenzorokból kettő is megjelenhet.

## Jogosultságok a brokeren

Az alábbi Mosquitto ACL a fenti példához tartozik. A mentőprogramnak elég az írási jog. A Home Assistant külön fiókot kapjon, amellyel olvashatja az állapotokat és a Discovery-üzeneteket, és a saját MQTT-forgalmát is kezelheti. Védd a brokert és az adatkönyvtárat. Az azonosítókból, az ütemezésből, a tárhelyadatokból és a futásokból következtetni lehet a rendszer működésére. Az új topicokon nem jelenik meg parancs, útvonal, hitelesítő adat vagy nyers hibaüzenet. A régi értesítési topicok retain- és QoS-beállításai külön érvényesek. Az üzenetben a hibakódot kapod meg, a részleteket a helyi logban találod.

```text
user backup_homelab
topic write backupeverything/v1/homelab/#
topic write homeassistant/sensor/be_homelab/+/config
topic write homeassistant/binary_sensor/be_homelab/+/config
topic write backup/homelab/status
topic write backup/homelab/jobs/+
topic write backup/homelab/events/+
```

## MQTT v1

A táblázatban szereplő topicok elé írd oda a `backupeverything/v1/<instance_id>/` előtagot. A szolgáltatás induláskor, az állapotjelentések változásakor és minden heartbeatnél QoS 1-gyel küld adatot. A gyorsan egymást követő változásokból előfordulhat, hogy csak az utolsót látod. Hiba után a következő időköz elteltével a friss állapotot küldi el, a régi üzeneteket nem gyűjti sorba. Egy küldésre legfeljebb három másodperc jut, a folyamat leállítására még egy. Az önálló CLI-futtatás frissíti a statisztikát és elküldi a szokásos értesítéseket. A folyamatos monitorozáshoz futnia kell az ütemezőnek.

| Topic vége | Tartalom | Retained |
| --- | --- | --- |
| `heartbeat` | `online` logikai érték és `updated_at` UTC-időbélyeg | Nem |
| `status` | A példány állapota | Igen |
| `jobs/<name>/state` | Egy feladat állapota, a letiltottaké is | Igen |
| `storage/<id>/state` | Egy helyi cél adatai | Igen |

A tárhely azonosítója `<feladat>-mirror`, `<feladat>-archive` vagy `<feladatnév hossza>-<feladat>-<másolat neve>-copy`. Utóbbira példa a `9-documents-usb-copy`. A program SSH-n nem kérdez le tárhelyadatokat. Az `updated_at` minden üzenetben ISO 8601 formátumú UTC-időbélyeg. A hiányzó mező vagy a JSON `null` ismeretlen értéket jelöl. Az alábbi példa egy UTC szerint ütemezett, archívum nélküli tükrözést mutat a táblázat sorrendjében.

```json
{"online":true,"updated_at":"2026-12-18T04:00:00Z"}
```

`status`

```json
{
  "instance_id":"homelab","version":"0.1.0","uptime_seconds":7200,
  "updated_at":"2026-12-18T04:00:00Z","configuration_valid":true,"statistics_available":true,
  "health":"healthy","total_jobs":1,"enabled_jobs":1,"disabled_jobs":0,
  "running_jobs":0,"successful_jobs":1,"failed_jobs":0,"overdue_jobs":0,
  "last_execution":"2026-12-18T03:02:22Z","next_execution":"2026-12-19T03:00:00Z",
  "total_backup_size_bytes":null,"successful_executions":125,"failed_executions":1
}
```

`jobs/documents/state`

```json
{
  "updated_at":"2026-12-18T04:00:00Z","enabled":true,"status":"success","running":false,
  "overdue":false,"schedule":"0 3 * * *","next_execution":"2026-12-19T03:00:00Z",
  "last_status":"success","last_execution":"2026-12-18T03:02:22Z",
  "last_successful_execution":"2026-12-18T03:02:22Z","last_failed_execution":"2026-12-12T03:01:00Z",
  "last_duration_seconds":142,"last_backup_size_bytes":null,"last_transferred_bytes":1024,
  "last_transferred_files":2,"backup_count":null,"last_exit_code":0,"last_error":null,
  "total_executions":126,"successful_executions":125,"failed_executions":1
}
```

`storage/documents-mirror/state`

```json
{"updated_at":"2026-12-18T04:00:00Z","available":true,"capacity_bytes":10000000000,
 "free_bytes":3000000000,"used_bytes":7000000000,"usage_percent":70,
 "low_space":false,"backup_size_bytes":null}
```

## Szenzorok

A Home Assistant példányonként egy eszközt hoz létre. A 44 szenzortípusból 19 a példányhoz tartozik, 18 feladatonként, hét pedig helyi célonként jelenik meg. A logikai értékekhez bináris szenzor tartozik. Az időpontok UTC szerinti szövegek, a mért értékek és a számlálók egész számok. Az összesített futásszámlálók állapotosztálya `total_increasing`. Ha az érték csökken, a Home Assistant úgy veszi, hogy a számláló újraindult. A többi mérésé `measurement`. A verzió, a heartbeat időpontja és az ütemezés a diagnosztikai adatok között jelenik meg.

### Példány

| Mező | Jelentés |
| --- | --- |
| `online` | Érkezik-e heartbeat. A mentések eredményétől független. |
| `health` | Összesített állapot szövegesen, a táblázat alatti szabályok szerint |
| `version`, `instance_id` | A CLI által kiírt verzió és a beállított azonosító, szövegként |
| `uptime_seconds`, `updated_at` | A szolgáltatás indulása óta eltelt másodpercek és az állapotfrissítés időpontja |
| `configuration_valid` | A betöltött konfiguráció érvényessége. Ha a szolgáltatás el sem indul, nem tud üzenni. A YAML átírása önmagában nem módosítja a betöltött beállításokat. |
| `total_jobs`, `enabled_jobs`, `disabled_jobs` | Az összes, az engedélyezett és a letiltott feladatok száma |
| `running_jobs`, `successful_jobs`, `failed_jobs`, `overdue_jobs` | Hány engedélyezett feladat fut, zárult legutóbb sikerrel vagy hibával, illetve van késésben. A csoportok átfedhetik egymást. |
| `last_execution`, `next_execution` | Az engedélyezett feladatok közül a legutóbbi befejezés és a legközelebbi tervezett indulás |
| `total_backup_size_bytes` | A legutóbbi ellenőrzött tar.gz fájlok összmérete, ha minden engedélyezett feladatnál ismert. Minden archívum egyszer számít bele, az SSH-s feltöltéshez készült ideiglenes fájl is. A tükrök és a tömörítés nélküli másolatok mérete kimarad. |
| `successful_executions`, `failed_executions` | A feladatok futásszámlálóinak összege, a letiltottakéval együtt. Egyetlen feladatnak több hibás futása is lehet. |

A protokollban a `statistics_available` logikai mező külön jelzi, hogy elérhető-e a statisztika. A `health` értéke `critical`, ha valamelyik feladat hibával, részleges eredménnyel vagy megszakítással zárult, késik, vagy valamelyik cél nem érhető el. Kevés szabad helynél `warning` az állapot. Ha egyik sem áll fenn, de hiányzik a statisztika, bizonytalan a cél elérhetősége vagy a határidő, esetleg nincs engedélyezett feladat, az eredmény `unknown`. Ha még van olyan feladat, amelyik egyszer sem sikerült, `warning` jelenik meg. Minden más esetben `healthy`. Az értékelésbe csak az engedélyezett feladatok számítanak bele.

### Feladat

| Mező | Jelentés |
| --- | --- |
| `enabled`, `running`, `overdue` | Engedélyezve van-e, fut-e, illetve késik-e a mentés |
| `status` | Pillanatnyi állapot szövegként. Lehetséges értékei `disabled`, `running`, `never_run`, `success`, `partial`, `failed`, `interrupted` és `unknown`. |
| `last_execution`, `last_successful_execution`, `last_failed_execution` | A legutóbbi befejezés, teljes siker és sikertelen futás időpontja |
| `next_execution`, `schedule` | A következő indulás és az ötmezős cron-kifejezés a beállított időzóna szerint |
| `last_duration_seconds` | A legutóbbi futás hossza másodpercben |
| `last_backup_size_bytes` | Az ellenőrzött tar.gz fájl mérete akkor is, ha csak az SSH-s feltöltés idejére készült. Ha nem készült archívum, az érték ismeretlen. |
| `last_transferred_bytes`, `last_transferred_files` | A sikeresen befejezett forrásoldali rsync műveletek során átvitt normál fájlok összesített logikai mérete bájtban és a fájlok száma. A másolatok és a protokoll többletforgalma kimaradnak. Sikertelen szinkronizálás vagy nem értelmezhető rsync-összesítés esetén ismeretlen. |
| `backup_count` | A megőrzési szabály névmintájának megfelelő kész elsődleges archívumok száma. Archívumkönyvtár nélkül ismeretlen. |
| `last_exit_code`, `last_error` | Kilépési kód és az első, biztonságosan közzétehető szöveges hibakód. Kényszerített leállás után a kilépési kód nem állapítható meg. |
| `successful_executions`, `failed_executions` | A feladat sikeres és sikertelen futásainak száma |

A JSON-ban a `last_status` a legutóbbi eredményt vagy a `never_run` értéket őrzi az új futás közben is. A `total_executions` a két számláló összege.

### Tárhely

| Mező | Jelentés |
| --- | --- |
| `available` | Írható-e a cél, rendben van-e a mount és a sentinel. Ha a `force` engedélyezett, a meglévő, írható szülőkönyvtár is elegendő lehet. |
| `capacity_bytes`, `free_bytes`, `used_bytes` | A fájlrendszer kapacitása, felhasználható szabad és foglalt területe bájtban a df szerint. A fenntartott blokkok miatt az összeg eltérhet a kapacitástól. |
| `usage_percent` | A df által jelzett százalékos foglaltság |
| `low_space` | Igaz, ha a szabad hely a MiB-ban megadott tartalék alá csökken, vagy elfogytak a szabad inode-ok. |
| `backup_size_bytes` | Az itt tárolt, névmintának megfelelő kész archívumok logikai összmérete. Tükörnél vagy hard linkkel hivatkozott archívumnál ismeretlen. |

A tárhelyek lekérdezésére összesen öt másodperc jut. A program egy percig újra felhasználhatja az eredményt, és a feladatok állapotváltozásakor is frissíti. Közös fájlrendszernél ugyanazokat az adatokat több célnál is láthatod. Ne add össze őket. A program csak az archívumkönyvtár közvetlen tartalmát vizsgálja, a könyvtárfát nem járja be.

## Elérhetőség és késések

A rövid MQTT-kapcsolatokhoz nem használható megbízhatóan a példány egészére érvényes Last Will. Tekintsd elérhetetlennek a példányt, ha `online:false` üzenetet kapsz, vagy három heartbeat kimarad. Leálláskor a program megpróbálja elküldeni az offline állapotot. A Discovery az `expire_after` beállítást és az élő heartbeatet használja. A brokeren maradt retained üzenet önmagában nem igazolja az elérhetőséget. Hálózati hiba, broker-újraindítás vagy váratlan leállás után nézd meg az időbélyegeket is. A mentés akkor is futhat, ha a monitorozás vagy a hálózat hibája miatt nem érkezik heartbeat.

A program a telepített Supercronicot kérdezi le egy érdemi műveletet nem végző crontabbal. Így a beállított időzóna és az óraátállítás szabályai is érvényesülnek. A következő időpontokat az esedékességig eltárolja a memóriában. Ha nem tudja értelmezni a választ, az időzítés ismeretlen. Az első megfigyelt ütemezett indulást a `deadlines.json` fájlban is rögzíti, így a határidő újraindítás után is megmarad. Az ettől az időponttól kezdve sikeresen befejezett mentés teljesíti az elvárást, akkor is, ha kézzel indítottad. **Egy óra türelmi idő** után a feladat késésben van, ha addig nem fejeződött be sikeresen. Hosszú mentésnél ezért futás közben is kaphatsz riasztást. A további kihagyott indulások nem tolják ki a határidőt. Letiltott feladatnak nincs határideje. Új ütemezés, időzónaváltás vagy hiányzó metaadat esetén a következő megfigyelt időponttól indul a figyelés. A korábbi időszakra nincs visszamenőleges ellenőrzés. Ha a fájl nem írható, újraindításkor elveszhet a határidő.

## Statisztika és eltávolítás

A `/data/statistics.json` sémájának verziója 1, független az alkalmazás verziójától. A `schema_version` egész szám, a `created_at` és az `updated_at` UTC-időbélyeg. Az `instance` a három futásszámlálót tartalmazza. A `jobs` alatt feladatnév szerint találod a számlálókat és a fent felsorolt, legutóbbi eredményre vonatkozó mezőket. Minden befejezett feladat egyszer számít. A részleges és a megszakadt mentés hibának számít. Induláskor a program a feladat lockja mellett rendezi a beragadt futásokat, a helyreállítás időpontjával. A kihagyott futások, az ellenőrzés és a dry-run nem számítanak bele. Ha nincs fájl, új készül. A hibás fájlok szükség esetén sorszámmal kiegészített `.old` végződést kapnak. Írási hiba miatt egy-egy futás kimaradhat. [Számlálók nullázása](README.hu.md#tartós-statisztika).

A törölt feladatok adatai induláskor vagy a következő statisztikafrissítéskor kikerülnek a fájlból. Az átnevezett feladat újnak számít. Az összesített értékek ilyenkor csökkenhetnek. A statisztika törlése nem érinti a szokásos állapotjelentéseket és az MQTT-metaadatokat.

A Discovery induláskor, küldési hiba után és óránként retained üzeneteket küld a `<prefix>/<sensor vagy binary_sensor>/be_<példány>/<objektum>/config` topicokra. Az azonosítót a példány, a feladat vagy tárhely és a mező neve határozza meg. A program a pontos topicokat a `topics-<példány>.json` fájlban tartja nyilván. A feleslegessé vált beállításokat és állapotokat üres retained üzenettel törli. Ha egy példányt megszüntetsz, először kapcsold ki a monitorozást és a Discoveryt. Az MQTT maradjon bekapcsolva, az azonosítót és a topiclistát tartsd meg. Hozd létre újra a konténert, majd leállítás előtt ellenőrizd, hogy eltűntek-e a régi üzenetek. Ha csak a Discoveryt kapcsolnád ki, elég a `homeassistant.enabled` értékét átírnod.

Ha a régi broker nem elérhető, várd meg, amíg helyreáll a kapcsolat. Ha már kikapcsoltad az MQTT-t, megszüntetted a példányt, megváltozott az azonosító vagy elveszett a topiclista, megfelelő jogosultságú klienssel nézd át a régi topicokat. **Egyenként töröld az ellenőrzött topicok tartalmát**, szükség esetén a korábbi értesítéseket is. A példa a Mosquitto kliens konfigurációjából olvassa a hitelesítő adatokat.

```bash
mosquitto_pub -h mqtt.example.net -p 8883 --cafile /etc/ssl/certs/ca-certificates.crt \
  -q 1 -r -n -t homeassistant/sensor/be_homelab/job_documents_status/config
```

## Dashboardok és értesítések

A **Beállítások → Irányítópultok** alatt hozz létre egy üres dashboardot, és nyisd meg. Válaszd az **Irányítópult szerkesztése → ⋮ → Nyers konfiguráció szerkesztése** menüpontot. Az üres konfiguráció helyére másold be az egyik teljes fájlt. Mindegyik tartalmazza a `views` részt is, ezért ne a kártyaszerkesztőbe illeszd be. Nem kell hozzájuk egyedi komponens vagy segédentitás.

- [Kompakt nézet](examples/homeassistant/dashboard-minimal.yaml). A példány állapotát és az időpontokat mutatja. Cseréld le a `homelab` azonosítót.
- [Részletes nézet](examples/homeassistant/dashboard-detailed.yaml). Figyelmeztetést, feladatadatokat, tárhelymérőt és grafikonokat is kapsz. A `documents` helyére a saját feladatod nevét írd. Ha csak tükrözöl, az archívum mérete ismeretlen. A műszer színhatárai függetlenek a beállított tartaléktól.
- [Több példány](examples/homeassistant/dashboard-multi-instance.yaml). A példában a `homelab`, az `asgard` és a `munkanaplo-server` szerepel. Új szerverhez másold le az egyik kártyát és a hozzá tartozó bejegyzéseket az áttekintésben és mindkét grafikonon. Törléskor ugyanezeket vedd ki. A legutóbbi siker és a tárhelyriasztás szerverenként a példában szereplő documents feladatra vonatkozik.

Beillesztés előtt a **Fejlesztői eszközök → Állapotok** alatt ellenőrizd az entitásazonosítókat. Az alapértelmezett nevekben kisbetűk és aláhúzások szerepelnek, például `munkanaplo_server`. Átnevezés vagy névütközés miatt eltérhetnek a tényleges azonosítók. A grafikonokhoz a Recorder előzményei kellenek.

Az [automations.yaml](examples/homeassistant/automations.yaml) hat listaelemét fűzd az `automation: !include automations.yaml` sorral betöltött fájlhoz. Egyenként is felveheted őket a **Beállítások → Automatizálások és jelenetek → Automatizálás létrehozása → Szerkesztés YAML-ban** menüben. Ilyenkor egyetlen bejegyzést másolj be a listaelemet jelölő első kötőjel nélkül. A `notify.mobile_app_my_phone` helyére a saját értesítési műveletedet írd. Igazítsd az azonosítókat a rendszeredhez, ellenőrizd a konfigurációt, majd töltsd újra az automatizálásokat. Hibánál és késésnél az állapotváltáskor érkezik értesítés. A helyhiánynak és a helyreállt állapotnak két percig, az elérhetetlenségnek öt percig kell fennállnia. Az összefoglaló a Home Assistant helyi ideje szerint 08:00-kor érkezik. Újratöltéskor a folyamatban lévő várakozások elölről indulnak.

Ha hiányoznak az entitások, nézd át az ütemező logját, az ACL-t, a TLS-beállításokat, az azonosítót, a prefixet és a retained konfigurációkat. Külön olvasói fiókkal iratkozz fel, és várj egy élő heartbeatre. Ha nincs statisztika, ellenőrizd a jogosultságokat, a szabad helyet és a `.old` fájlokat. Tárhelyhibánál először a csatolt célt és a sentinelt nézd meg, csak utána változtass a tartalékon.

[MQTT Discovery](https://www.home-assistant.io/integrations/mqtt/#mqtt-discovery) · [MQTT sensor](https://www.home-assistant.io/integrations/sensor.mqtt/) · [MQTT binary sensor](https://www.home-assistant.io/integrations/binary_sensor.mqtt/) · [Gauge](https://www.home-assistant.io/dashboards/gauge/) · [History graph](https://www.home-assistant.io/dashboards/history-graph/) · [Conditional](https://www.home-assistant.io/dashboards/conditional/) · [Automation YAML](https://www.home-assistant.io/docs/automation/yaml/)
