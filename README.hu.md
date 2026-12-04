# Docker Backup

[English](README.md) · Magyar

A Docker Backup az rsync segítségével tükrözi a Linuxon található fájlokat és könyvtárakat. A forrásokat, a célokat és az ütemezést a `config.yaml` fájlban állíthatod be. Ugyanebben a fájlban adhatod meg az adatbázis-exportok, az archiválás és a monitorozás beállításait.

## Tartalom

- [Gyors kezdés](#gyors-kezdés)
- [A mentés működése](#a-mentés-működése)
- [A gazdagép fájlrendszere és a csatolások](#a-gazdagép-fájlrendszere-és-a-csatolások)
- [Feladatok és ütemezés](#feladatok-és-ütemezés)
- [Gyakorlati példák](#gyakorlati-példák)
- [Adatbázis-exportok és konzisztencia](#adatbázis-exportok-és-konzisztencia)
- [Archívumok, másolatok és megőrzés](#archívumok-másolatok-és-megőrzés)
- [Konfigurációs referencia](#konfigurációs-referencia)
- [Parancssor és napi használat](#parancssor-és-napi-használat)
- [Naplók és a konténer állapota](#naplók-és-a-konténer-állapota)
- [MQTT-monitorozás](#mqtt-monitorozás)
- [Home Assistant](#home-assistant)
- [Mentések visszaállítása](#mentések-visszaállítása)
- [Hibaelhárítás](#hibaelhárítás)
- [Biztonság és korlátok](#biztonság-és-korlátok)
- [Futtatás közvetlenül Linuxon](#futtatás-közvetlenül-linuxon)
- [Fejlesztés és tesztelés](#fejlesztés-és-tesztelés)

## Gyors kezdés

### Telepítés

Klónozd a tárolót egy Dockerrel és Compose-zal felszerelt Linux-gazdagépre. A klónozott tároló gyökérkönyvtárában másold a helyére a minimális YAML-példát.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Konfiguráció

Szerkeszd a `config.yaml` fájlt, és állítsd be a `sources`, a `destination` és a `schedule` mezőt. Az útvonalak `/` jellel kezdődnek, és a gazdagépen kijelölt gyökérkönyvtárból értendők.

```yaml
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/docker-backup-demo/source
    destination: /srv/docker-backup-demo/backups/documents
    # force: true
```

A forrásoknak létezniük kell a feladat futásakor. Hozd létre előre a célkönyvtárat, vagy állítsd be a feladatnál a `force: true` értéket, hogy a mentés létrehozhassa. A meglévő célkönyvtáron belül a mentés maga hozza létre a fájlokat és az alkönyvtárakat.

Az alapértelmezett Compose-fájl írhatóan csatolja a gazdagép `/` könyvtárát. Ha csak egy szűkebb könyvtárfát szeretnél átadni a konténernek, állítsd be az alábbi értéket az `.env` fájlban.

```dotenv
BACKUP_HOST_ROOT=/mnt
```

Ezzel a beállítással a YAML-ban szereplő `/srv/photos` a gazdagép `/mnt/srv/photos` könyvtárára mutat. A YAML-ban megadott útvonalat ugyanúgy használhatod. Gondoskodj róla, hogy a konténer olvashassa a forrást és írhassa a célt.

### Az alkalmazás indítása

```bash
docker compose up -d --build
```

A Compose csak olvashatóként csatolja a `config.yaml` fájlt. Az állapotadatok és alapértelmezés szerint a futási naplók egy névvel ellátott kötetre kerülnek. A mellékelt feladat UTC szerint minden óra 0. percében fut.

### Az első mentés ellenőrzése

Várd meg az első ütemezett futást, vagy futtasd ezeket az ellenőrzéseket a klónozott tároló gyökérkönyvtárából.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

A próbaüzem írás nélkül ellenőrzi a forrásokat és a célokat. A tényleges futás után keresd a `status=success` állapotot.

### Opcionális próbakörnyezet

Használd a mellékelt minimális YAML-t, és hozz létre egy elkülönített könyvtárfát a klónozott tárolón belül.

```bash
demo="$PWD/demo-host/srv/docker-backup-demo"
mkdir -p "$demo/source" "$demo/backups/documents"
printf 'Hello from the source\n' > "$demo/source/hello.txt"
realpath demo-host
```

Az `.env` fájlban állítsd a `BACKUP_HOST_ROOT` értékét a kiírt útvonalra, majd indítsd el a szolgáltatást a Compose-zal. Az első mentés után hasonlítsd össze a mintafájlt a tükörben lévő másolatával.

```bash
sudo cmp "$demo/source/hello.txt" \
  "$demo/backups/documents/srv/docker-backup-demo/source/hello.txt"
```

### Haladó használat

A [gyakorlati példák](#gyakorlati-példák) bemutatják a több feladatot, az archívumokat, a külső és távoli másolatokat, az adatbázis-mentést és a monitorozást. A példákban csak a szükséges könyvtárak vannak csatolva, a források csak olvashatók. A szabad hely alapértelmezett ellenőrzéséhez legyen legalább 1024 MiB szabad hely a mentés fájlrendszerén.

<details>
<summary>A teljes Compose-fájl megjelenítése</summary>

```yaml
services:
  backup:
    build:
      context: .
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      HOST_ROOT: /host
    volumes:
      - type: bind
        source: "${BACKUP_HOST_ROOT:-/}"
        target: /host
        bind:
          create_host_path: false
      - type: bind
        source: ./config.yaml
        target: /app/config.yaml
        read_only: true
        bind:
          create_host_path: false
      - type: volume
        source: state
        target: /app/state
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  state:
```

</details>

## A mentés működése

1. Induláskor a szolgáltatás ellenőrzi a konfigurációt, és elmenti annak privát pillanatképét. Létrehozza és ellenőrzi a crontabot, majd végrehajtja az indulásra beállított feladatokat. Ezután a Supercronic az előtérben fut.
2. Minden futás megszerzi a feladat saját zárolását, majd alapértelmezés szerint vár a globális zárolásra. A mentés megnyitja a futási naplót, rögzíti a `running` állapotot, ellenőrzi az elsődleges célt, és futtatja az esetleges előparancsokat.
3. Szinkronizálás előtt a mentés ismét ellenőrzi a célt, valamint az összes forrást. Minden forrás a saját alkönyvtárfájába vagy fájljába kerül. Alapértelmezés szerint a tükör megtartja a forrásban már nem szereplő fájlokat.
4. Bekapcsolt archiválásnál a mentés az aktuális feladat tükrözött forrásait tömöríti. Ellenőrzi az archívumot, egyetlen atomi művelettel véglegesíti, majd külön-külön próbálkozik az egyes másolatok elkészítésével.
5. Az utóparancsok a sikeres elsődleges szinkronizálás és, ha be van kapcsolva, a sikeres elsődleges archiválás után futnak. Sikeres utóparancsok után a mentés azokon a célokon érvényesíti a megőrzési szabályokat, amelyekre ellenőrzött archívum került. Végül rögzíti a futás eredményét. Sikertelen vagy részleges futásnál megőrzi a korábbi sikeres futás időpontját.

Az rsync a normál fájlok mérete és módosítási ideje alapján állapítja meg, hogy változtak-e. Átmásolja a jogosultságokat és a módosítási időket, numerikus azonosítókat használ, és a forráskönyvtáron belüli szimbolikus linkeket linkként őrzi meg. A speciális fájlokat, például az eszközfájlokat és a socketeket kihagyja. A tulajdonos megőrzése a futtató felhasználó jogosultságaitól és a cél fájlrendszerétől függ. A hard linkek, az ACL-ek és a kiterjesztett attribútumok megőrzése külön bekapcsolható. A hard linkeket egy-egy könyvtárátvitelen belül őrzi meg. A forrás útvonalának és a tükör gyökérútvonalának minden eleme tényleges könyvtár vagy fájl kell legyen, szimbolikus link nélkül. Ez egyetlen fájlból álló forrásra is érvényes.

### A tükör szerkezete és a kizárások

A `/srv/photos` és a `/home/alex/notes` forrás megőrzi a szülőkönyvtárait a `/srv/backup/mixed` alatt.

```text
/srv/backup/mixed/
├── home/alex/notes/
└── srv/photos/
```

A `preserve_path: false` beállítással a két könyvtár a saját nevével közvetlenül a tükör gyökerébe kerül.

```text
/srv/backup/mixed/
├── notes/
└── photos/
```

A könyvtár tartalma mindkét módban a forráskönyvtár neve alá kerül, akkor is, ha a megadott útvonal perjelre végződik. Egyetlen fájl a neki megfelelő fájlútvonalra kerül. Ha csak az utolsó útvonalelemet tartod meg, azok neve egy feladaton belül nem ismétlődhet. Őrizd meg a tükör régi tartalmát, amíg nem ellenőrizted az új elrendezést vagy a módosított forrásokat. Ha kiveszel egy forrást a konfigurációból, a hozzá tartozó régi alkönyvtárfa a tükörben marad.

Az `exclude` az rsync mintáit alkalmazza az egyes forráskönyvtárakon belül. A `".git/"` például bármely szinten illeszkedik, a `"/cache/***"` a forrás gyökerében lévő teljes gyorsítótárra vonatkozik, a `"*.tmp"` pedig az ideiglenes fájlnevekre illeszkedik. A külön megadott fájlforrás mindig bekerül a mentésbe. A tükörben már létező kizárt elemek alapértelmezés szerint védettek a törléstől. Az archívum az adott feladat kiválasztott útvonalain lévő tükörtartalomból készül, így ezekben az alkönyvtárakban régi vagy korábban kizárt fájlok is bekerülhetnek.

A `sync.delete: false` beállítással a forrásból törölt fájl másolata a következő futás után is megmarad. A `sync.delete: true` esetén az rsync az adott forrás tükörbeli alkönyvtárából is törli. A tükör többi alkönyvtárát ez a törlés nem érinti. Mielőtt meglévő tükrön bekapcsolod a törlést, nézd át a próbaüzem kimenetében a `*deleting` sorokat. Ha bármelyik kötelező forrás hiányzik, a futás a szinkronizálás előtt leáll. Az rsync 0 kilépési kódja sikeres átvitelt jelent. Minden más érték hibát jelez, beleértve a részleges átvitelt jelző 23-at és a menet közben eltűnt forrásfájlokat jelző 24-et. Az aktív fájlrendszer futás közben változhat. Ha később hiba történik, a már frissített fájlok és végrehajtott törlések megmaradhatnak.

## A gazdagép fájlrendszere és a csatolások

A Compose a gazdagépen a `BACKUP_HOST_ROOT` változóval kiválasztott könyvtárat csatolja a konténer `/host` útvonalára. Minden helyi YAML-útvonal `/` jellel kezdődik, és ezen a csatoláson belül értendő. Az alkalmazás eléjük teszi a `HOST_ROOT=/host` előtagot. Alapbeállításokkal a YAML-beli útvonalak megegyeznek a gazdagép abszolút útvonalaival. Közvetlen Linux-futtatásnál, `HOST_ROOT=''` beállítással, a YAML-beli útvonalak a gazdagép `/` könyvtárából értendők.

| Útvonal a `config.yaml` fájlban | Útvonal a gazdagépen alapértelmezett csatolással | Útvonal a gazdagépen `BACKUP_HOST_ROOT=/mnt` mellett |
| --- | --- | --- |
| `/srv/photos` | `/srv/photos` | `/mnt/srv/photos` |
| `/backup/photos` | `/backup/photos` | `/mnt/backup/photos` |

Ez a megfeleltetés a beállított naplókönyvtárakra, a helyi másolatokra, az archívumkönyvtárakra, a csatolások ellenőrzésére és a hitelesítő adatokat tároló fájlokra is vonatkozik. A távoli SSH-célok útvonalai a távoli gépen értendők.

A kiválasztott gyökérkönyvtárnak már léteznie kell. A konténer ott írhat, ahol erre jogosultsága van. Szűkebb gyökérkönyvtárral korlátozhatod a konténer számára elérhető fájlrendszert. A csak olvasható források és az írási hozzáférés pontos beállításához használj egy olyan példát, amely külön bind csatolásokat ad meg. Minden csatolás célja a `/host` és a YAML-ban megadott útvonal együttese legyen, `bind.create_host_path: false` beállítással. Indítás előtt készítsd elő a csatolások gyökérkönyvtárait. Egy `force: true` beállítású feladat létrehozhatja a célkönyvtárát egy meglévő, írható csatoláson belül. [Docker bind csatolások](https://docs.docker.com/engine/storage/bind-mounts/)

A csatolt gyökérkönyvtár megváltoztatása vagy a konfigurációs fájl cseréje után hozd létre újra a szolgáltatás konténerét a `docker compose up -d --force-recreate backup` paranccsal. Ha közvetlenül a meglévő, csatolt YAML-fájlba írsz, egy újraindítás betölti a módosításokat.

### Külső fájlrendszerek

Ha egy külső meghajtó vagy hálózati megosztás nincs felcsatolva, a Docker bind csatolása a rendszerlemez egy közönséges könyvtárára mutathat. Ezeknél a csatolásoknál és azoknál, amelyek a fájlrendszer azonosságától függenek, tartsd meg a `bind.create_host_path: false` beállítást. Ellenőrizd, hogy a fájlrendszer fel van csatolva a gazdagépen, majd helyezz rá egy egyedi jelzőfájlt, például a `/mnt/backup-ssd/.docker-backup-drive` fájlt. Állítsd be a `required_mount` és a `sentinel` mezőt minden érintett forrásnál, tükörnél, archívumnál vagy helyi másolatnál. Dockerben a pontos csatolási pontnak láthatónak kell lennie, és a rajta lévő jelzőfájl tartalmának egyeznie kell az elvárt értékkel. Közvetlen Linux-futtatásnál a pontos csatolási pont jelzőfájl nélkül is ellenőrizhető. A `sentinel` önmagában is használható, ha a jelzőfájl ugyanazon a csatolt fájlrendszeren van, mint az adat. [Példa külső meghajtóra](examples/external-drive/README.md)

A Docker bind csatolásai alapértelmezés szerint privát csatolásterjedést használnak. Ha a gazdagépen a konténer indulása után csatolsz fel vagy újra egy fájlrendszert, a konténer továbbra is a régi csatolást vagy az alatta lévő könyvtárat láthatja. A gazdagépen ellenőrizd a fájlrendszert a `findmnt --mountpoint /mnt/backup-ssd` paranccsal, és hozd létre újra a konténert. A jelzőfájl a konténer által látott fájlrendszert azonosítja. A gazdagép azóta másik fájlrendszerre válthatott. A mentés elutasítja az átviteli fán belüli beágyazott csatolásokat és azokat a bind csatolásokat, amelyek miatt ugyanazon a fájlrendszeren átfednek az útvonalak. Beágyazott csatolásokat tartalmazó forrásfához válassz szűkebb forráskönyvtárakat.

## Feladatok és ütemezés

Minden feladathoz egy szabványos, ötmezős cron kifejezést kell megadni. A mezők sorrendben a percet, az órát, a hónap napját, a hónapot és a hét napját jelölik. Eltérő gyakorisághoz hozz létre külön feladatokat, és adj mindegyiknek saját célt.

| Kifejezés | Ütemezés |
| --- | --- |
| `*/5 * * * *` | Ötpercenként |
| `*/30 * * * *` | Minden óra 0. és 30. percében |
| `0 * * * *` | Óránként, egész órakor |
| `0 */2 * * *` | Kétóránként, egész órakor |
| `0 3 * * *` | Naponta 03:00-kor |
| `0 4 * * 0` | Vasárnap 04:00-kor |
| `0 3 1 * *` | A hónap első napján 03:00-kor |

Az ütemezés módosításához írd át a feladat `schedule` mezőjét, ellenőrizd a fájlt, majd indítsd újra a szolgáltatást, vagy hozd létre újra a konténerét. A letiltott feladatok kimaradnak a crontabból, az induláskori futásokból és a `--all` futásból. A `run_on_startup: true` beállítás minden újraindításkor egyszer lefuttatja az engedélyezett feladatot, mielőtt a Supercronic elindul. Az elmaradt futásokat a szolgáltatás nem pótolja. A Supercronic ugyanazt az időzónát használja, mint a naplók, az állapotadatok és az MQTT-időbélyegek. Óraátállításkor egy helyi időpont kimaradhat vagy kétszer fordulhat elő. Használj UTC-t, ha el szeretnéd kerülni ezt az ütemezésben.

A feladat saját zárolása megelőzi a globális futási zárolást. Ha ugyanaz a feladat már fut vagy várakozik, a második indítás kimarad. Alapértelmezés szerint a különböző feladatok megvárják egymást. A `scheduler.parallel_jobs: true` lehetővé teszi, hogy külön indított, független feladatok párhuzamosan fussanak. A `--all` és az induláskori futtatás a listában szereplő sorrendben, egyenként halad. A zárolásokat egy privát, tartós állapotkönyvtárban tárolja a szolgáltatás. A zárolás akkor oldódik fel, amikor a hozzá tartozó fájlleírót birtokló utolsó folyamat kilép. A támogatott telepítési mód egy mentési példány, saját célokkal és állapotadatokkal. Külön telepített példányokhoz használj külön könyvtárakat, állapotköteteket és MQTT-témákat.

Leállításkor a Supercronic megvárja az aktív feladatokat. A `stop_grace_period` értékét igazítsd a feladatok futási idejéhez. A feladatnak közvetlenül küldött SIGTERM vagy SIGINT leállítja a felügyelt műveletet, és lehetőség szerint rögzíti a megszakítást. A konténer kényszerített leállítása hiányos tükröt vagy részlegesen megírt fájlt hagyhat hátra. Újraindításkor, ha a feladat zárolása szabad, a korábbi `running` állapot `failed` értékre vált `JOB_INTERRUPTED` hibakóddal.

## Gyakorlati példák

Minden példakönyvtár tartalmaz egy teljes Compose-fájlt, konfigurációt, környezetiváltozó-mintát és használati útmutatót. Használhatod a mintaútvonalakat, vagy mindkét YAML-fájlt átállíthatod a saját adataidra. Indítás előtt készítsd elő a csatolandó könyvtárakat és a felsorolt külső erőforrásokat.

| Példa | Mit mutat be |
| --- | --- |
| [Egyetlen könyvtár](examples/minimal/README.md) | Óránkénti helyi mentés és kézi ellenőrzés |
| [Több forrás](examples/multiple-sources/README.md) | Két forráskönyvtár és mindkét útvonal-elrendezés |
| [Független feladatok](examples/multiple-jobs/README.md) | Dokumentumok 30 percenként, alkalmazás kétóránként, rendszerbeállítások hetente |
| [Kizárások és törlés](examples/exclusions/README.md) | A forrás gyökeréhez viszonyított minták és a tervezett törlések megjelenítése próbaüzemben |
| [Tömörített archívumok](examples/archives/README.md) | Napi tar.gz és öt archívum megőrzése |
| [Külső meghajtó](examples/external-drive/README.md) | Pontos csatolási pont és jelzőfájl ellenőrzése, célonkénti megőrzés |
| [Távoli SSH-mentés](examples/remote-backup/README.md) | Külön SSH-kulcs, a kiszolgáló azonosságának ellenőrzése, távoli megőrzés |
| [Adatbázisok](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL és SQLite exportálása |
| [MQTT](examples/mqtt/README.md) | Opcionális hitelesítés és állapotjelentés az MQTT-kiszolgálón |
| [Home Assistant](examples/home-assistant/README.md) | Érzékelők, hibaértesítések és a késő mentések felismerése |
| [Otthoni szerverkörnyezet](examples/homelab/README.md) | Több ütemezés, elő- és utóparancsok, tükrök, archívumok, meghajtóra és SSH-n készített másolatok, TLS-es MQTT |

## Adatbázis-exportok és konzisztencia

Az elő- és utóparancsok a megadott sorrendben, a mentési folyamat környezetében futnak a `bash -c` segítségével. A `docker exec` használatával például meghívhatják az alkalmazáskonténerbe már telepített adatbázisklienst. Exportáláskor először a végleges export könyvtárába írj egy ideiglenes fájlt, és csak sikeres export után nevezd át. A könyvtárat az exportáló konténerbe írhatóan, a mentést végző konténerbe csak olvashatóként csatold, hogy a mentés újra ellenőrizhesse és átmásolhassa a végleges fájlt. A konténer belső útvonala vagy a Docker által kezelt kötet csak külön csatolással válik láthatóvá a mentési folyamat számára.

A kapcsolódási adatokat privát kliensbeállítási fájlban, `.pgpass` fájlban, meglévő helyi hitelesítéssel vagy titoktárolóban kezeld. Relációs adatbázisnál olyan exportálási módszerre van szükség, amely biztosítja a mentett adatok konzisztenciáját. A MariaDB/MySQL `--single-transaction` kapcsolója tranzakciós táblákhoz használható, ha közben elkerülöd a séma módosítását. A nem tranzakciós táblák írását egyeztesd az exporttal. A `pg_dump` egy PostgreSQL-adatbázist exportál. Ha a szerepkörökre és a táblaterekre is szükség van, mentsd őket külön a `pg_dumpall --globals-only` paranccsal. Az SQLite parancssori kliense a saját kapcsolatán keresztül exportálhatja vagy mentheti az adatbázist. Egy aktív adatbázis fájljainak közvetlen másolásakor az adatok és a tranzakciós naplók eltérő időpontból származhatnak.

Egy sikertelen előparancs alapértelmezés szerint leállítja a feladatot. A `continue_on_error: true` engedi a további parancsok futását, rögzíti a hibát, és a futás eredménye legfeljebb részleges lehet. Egy sikertelen utóparancs miatt a futás meghiúsul, és kimarad a régi archívumok törlése. A `continue_on_error` ebben az esetben a későbbi utóparancsok futását teszi lehetővé. Az alapértelmezett időkorlát parancsonként 300 másodperc. Az elő- és utóparancsok üres szabványos bemenetet kapnak, de átirányítással vagy heredoc használatával kaphatnak saját bemenetet. A feladat megszakításakor a helyi parancsfolyamatok jelzést kapnak. A Dockeren vagy más távoli szolgáltatáson keresztül indított parancsok a helyi kliens kilépése után is futhatnak, ezért az export legyen biztonságosan megismételhető. A parancsok szövege kimarad a naplókból, és a próbaüzem kitakarja. A parancsok kimenete közvetlenül a futási naplóba és a konténer naplójába kerül. Kerüld a titkok kiírását és a parancsértelmező nyomkövetésének bekapcsolását.

## Archívumok, másolatok és megőrzés

Ha az archiválás be van kapcsolva, az archívum a szinkronizált tükörből készül. A benne szereplő elemek relatív útvonalakon, az eredeti könyvtárszerkezet vagy a beállított rövid elrendezés szerint találhatók. Az archívum neve, például `documents_2026-11-29_03-00-00_1795917600000000000_6ec7d9a21528.tar.gz`, a helyi időpontot, a Unix-epoch óta eltelt nanoszekundumokat és egy véletlen utótagot tartalmaz. A mentés a végleges archívum mellé ír egy privát `.partial` fájlt, ellenőrzi a gzip adatfolyamot és a tar szerkezetét, majd átnevezi a fájlt. A méret és az időtartam a naplóban és az állapotjelentésben is szerepel. Az alapértelmezett archívumkönyvtár `<destination>.archives/<job-name>`.

Helyi másolatnál a mentés a végleges átnevezés előtt ellenőrzi a fájl tartalmát. SSH-másoláshoz a távoli kiszolgálón létező és írható könyvtár, szigorú kiszolgálókulcs-ellenőrzés, nyilvános kulcsú hitelesítés, valamint rsync, Bash és GNU coreutils szükséges. Egyedi porthoz vagy címhez használj SSH-aliast. A távoli útvonal abszolút, és csak betűket, számjegyeket, pontot, aláhúzást, kötőjelet és perjelet tartalmazhat. A mentés GNU `df` segítségével ellenőrzi a távoli szabad helyet és inode-okat, külön ideiglenes útvonalra tölt fel, majd a végleges átnevezés előtt ellenőrzi a SHA-256 lenyomatot. Az előzetes ellenőrzés sikertelen, ha a távoli fájlrendszer nem tudja megbízhatóan megadni a szabad bájtok számát. Kapcsolati hiba vagy sikertelen átvitel után a korábbi kész másolatok elérhetők maradnak. Kényszerített leállításkor vagy a távoli gép elérhetetlensége miatt a takarítás ideiglenes fájlokat hagyhat hátra.

Minden archívumkönyvtár vagy másolati cél az adott feladat `retention_count` darab legújabb, kész archívumát őrzi meg. Célonként az alapértelmezés öt, a nulla pedig minden kész archívumot megtart. A mentés csak akkor töröl régi archívumokat az adott célról, ha ott egy új archívum ellenőrzése és a kötelező utóparancsok is sikeresek voltak. A többi feladat fájljait, az ideiglenes fájlokat, a szimbolikus linkeket és az eltérő nevű fájlokat figyelmen kívül hagyja. A sorrendet a fájlnévbe írt Unix-időbélyeg alapján állapítja meg, így a helyi időzóna változása nem befolyásolja. Az előzményekben olyan ellenőrzött elsődleges archívum is szerepelhet, amelynek másolása vagy utóparancsa később meghiúsult. A tükör az utoljára átmásolt fájlfát tartja meg, verzióelőzmények nélkül.

A mentés minden átvitel előtt ellenőrzi a csatolásokat és a szabad helyet, valamint a szabad inode-okat, ha a fájlrendszer jelenti őket. A `min_free_space_mb` mértékegysége MiB. A másolás előzetes ellenőrzése a tartalékon felül a kész archívum méretének megfelelő helyet is megkövetel. Tükrözésnél és tömörítésnél a szabad hely ellenőrzése csak az indulási küszöböt vizsgálja. A fájlméretek változása, a tömörítési arány, a kvóták és a párhuzamos írások miatt futás közben így is elfogyhat a hely. Helyhiány esetén a meglévő előzmények megmaradnak. Ha egy másolat sikertelen, a többi másolat elkészítése folytatódik, és sikeres elsődleges műveletek esetén a futás részleges eredményt kap.

## Konfigurációs referencia

Egyetlen YAML-dokumentumot használj. A hiányzó kötelező mezők, az ismeretlen mezők, a duplikált kulcsok, a hibás típusok, az átfedő írási útvonalak és a veszélyes forrás–cél párosítások érvénytelen konfigurációt eredményeznek. A feladat- és projektnevekben számít a kis- és nagybetűk különbsége. A táblázatok a beépített alapértékeket mutatják. Ha egy feladatból kihagysz egy örökölhető mezőt, és annak van értéke a `defaults` szakaszban, a feladat azt használja. A teljes konfiguráció példája a [config.example.yaml](config.example.yaml) fájlban található.

### Globális beállítások

| Mező | Típus és alapérték | Mikor állítsd be és mi történik |
| --- | --- | --- |
| `name` | Szöveg, `docker-backup` | A `name: homelab` azonosítja ezt a telepítést az állapotjelentésekben, és az alapértelmezett MQTT-előtag `/backup/homelab` lesz. Kihagyva a név `docker-backup`, az alapértelmezett előtag `/backup/docker-backup`. |
| `timezone` | Szöveg, a folyamat `TZ` értéke vagy `UTC` | Az `Europe/Budapest` IANA-időzónával a `0 3 * * *` budapesti idő szerint 03:00-kor fut. Ezt az időzónát követik a naplók és az állapotjelentések is. Ha kihagyod, a szolgáltatás a `TZ` értékét használja, ennek hiányában az UTC-t. |
| `scheduler.parallel_jobs` | Logikai érték, `false` | Állítsd `true` értékre, ha a külön indított, független lemezeket használó feladatok futhatnak egyszerre. Alapértelmezés szerint megvárják egymást, ami csökkentheti a lemez terhelését. A `--all` és az induláskori futtatás továbbra is sorban halad. |
| `logging.directory` | Abszolút útvonal a gazdagépen, nincs megadva | Használd a `/srv/backup-logs` útvonalat, ha egy gazdagépen futó naplógyűjtőnek közvetlen hozzáférés kell. A könyvtárnak léteznie kell, írhatónak kell lennie, és különüljön el a mentési adatoktól. Kihagyva a futási naplók a `BACKUP_STATE_DIR/logs` könyvtárba kerülnek. |
| `logging.retention_days` | Egész szám 0–36500, `10` | A `14` értékkel két hét futási naplóit tarthatod meg a hibakereséshez. A takarítás a fájl korát 24 órás napokban méri. Az alapérték 10 nap, a `0` kikapcsolja az alkalmazás naplóinak takarítását. |
| `logging.level` | Szöveg, `info` | A `debug` megjeleníti a zárolásra várás üzeneteit. A `warn` az alkalmazás figyelmeztetéseit és hibáit, az `error` csak a hibáit mutatja. Az alapértelmezett `info` a szokásos műveletekről is tájékoztat. A szinteknél nem számít a kis- és nagybetű, a parancsok kimenete pedig minden szinten bekerül a naplóba. |
| `defaults` | Leképezés, opcionális | A `defaults.sync.min_free_space_mb` értéke legyen `2048`, ha minden feladatnál 2 GiB tartalékot szeretnél. Az a feladat is örökli ezt az értéket, amely csak a `sync.delete` mezőt állítja át. A beágyazott leképezések mezőnként egyesülnek, a megadott listák teljesen lecserélik az örökölteket. Egy feladatnál az `exclude: []` törli az örökölt kizárásokat. A `defaults` nélkül minden feladat a beépített alapértékekből indul ki. |
| `jobs` | Nem üres lista, kötelező | Adj meg külön feladatot az óránként mentett dokumentumokhoz és a hetente mentett fotókhoz, ha eltér az ütemezésük vagy a céljuk. Mindegyiknek saját futási előzménye van. Legalább egy feladat kell az érvényes konfigurációhoz. |

### A feladatok és források mezői

| Mező | Típus és alapérték | Mikor állítsd be és mi történik |
| --- | --- | --- |
| `name` | Szöveg, kötelező | A `documents` névvel a `backup --job documents` paranccsal választhatod ki a feladatot, és így találod meg a naplókban és az állapotjelentésekben. A név egyedi, 1–63 ASCII-betűből, számjegyből, aláhúzásból vagy kötőjelből állhat, és betűvel vagy számjeggyel kezdődik. |
| `schedule` | Szöveg, kötelező | A `"0 3 * * *"` napi mentést ütemez 03:00-ra a beállított időzónában. Letiltott feladatnál is adj meg idézőjelbe tett, ötmezős cron kifejezést. |
| `sources` | Nem üres lista, kötelező | A `[/srv/photos, /srv/export.sql]` egy könyvtárat és egy külön fájlt tükröz egy futásban. Egy kötelező forrás hiánya a szinkronizálás előtt leállítja a futást. |
| `sources[].path` | Abszolút útvonal a gazdagépen, forrásleképezésben kötelező | A `path: /mnt/input-drive/reports` mellé megadhatod az adott forrás `required_mount` és `sentinel` mezőjét. Ha nincs szükség további beállításokra, elég közvetlenül az abszolút útvonalat megadni a listában. |
| `destination` | Abszolút útvonal a gazdagépen, kötelező | A `/srv/backup/photos` saját, írható tükörkönyvtárat ad a fotómentésnek, elkülönítve a többi feladattól és a forrásoktól. |
| `force` | Logikai érték, `false` | Állítsd `true` értékre, hogy az új feladat egy meglévő, írható bind csatoláson belül létrehozhassa a hiányzó tükörkönyvtárat. Alapértelmezés szerint a futás meghiúsul, ha a tükör gyökérkönyvtára hiányzik. A már meglévő gyökérbe mindkét esetben kerülhetnek fájlok és alkönyvtárak. |
| `enabled` | Logikai érték, `true` | Állítsd `false` értékre, amíg előkészíted a feladat célját. A feladat a konfigurációban marad, de az ütemezett, az induláskori és a `--all` futtatásból kimarad. Közvetlenül indítva is kimarad. Alapértelmezés szerint engedélyezett. |
| `preserve_path` | Logikai érték, `true` | A `false` rövidebb útvonalat ad, például a `/srv/photos` a `<destination>/photos` helyre kerül. Az utolsó útvonalelemeknek feladatonként egyedinek kell lenniük. Alapértelmezés szerint az eredeti útvonal megmarad, így a tükörben `<destination>/srv/photos` jön létre. |
| `run_on_startup` | Logikai érték, `false` | A `true` értékkel az engedélyezett feladat a telepítés után és minden újraindításkor lefut, még az ütemező elindulása előtt. Alapértelmezés szerint a feladat megvárja az ütemezett időpontot vagy a kézi indítást. |
| `exclude` | Szövegek listája, `[]` | A `["/cache/***", "*.tmp"]` kihagyja az egyes forráskönyvtárak gyökerében lévő gyorsítótárat és az ideiglenes fájlokat. A minták csak könyvtárforrásokra érvényesek. Üres listánál a mentés nem alkalmaz kizárási mintákat. |
| `pre_commands` | Lista, `[]` | Egy `docker exec app export-data` jellegű előparancs friss adatbázis-exportot készíthet a tükrözés előtt. Üres listánál a mentés a már meglévő forrásadatokat használja. [Adatbázis-exportálási példák](examples/databases/README.md) |
| `post_commands` | Lista, `[]` | Egy `/usr/local/bin/check-backup` jellegű utóparancs saját ellenőrzést végezhet a sikeres tükrözés és elsődleges archiválás után. A sikertelen utóparancs meghiúsítja a futást, és kimarad a régi archívumok törlése. Üres listánál nincs egyedi utóművelet. |
| `pre_commands[].command`, `post_commands[].command` | Nem üres szöveg, parancsleképezésben kötelező | Használj például `{command: "docker exec app export-data", timeout_seconds: 900}` leképezést, ha az exporthoz egyedi időkorlát kell. Az önmagában megadott parancsszöveg az alapbeállításokat használja. A parancsok a mentési folyamat környezetében futnak a `bash -c` segítségével. |
| `pre_commands[].timeout_seconds`, `post_commands[].timeout_seconds` | Egész szám 1–86400, `300` | A `900` érték legfeljebb 15 percet ad egy hosszabb exportnak. Kihagyva a parancs öt percet kap. Az időkorlát túllépése parancshibának számít. |
| `pre_commands[].continue_on_error`, `post_commands[].continue_on_error` | Logikai érték, `false` | Opcionális előparancsnál, például diagnosztikai adatgyűjtésnél, a `true` érték rögzíti a hibát, de engedi a mentést folytatódni. Az eredmény legfeljebb `partial` lehet. Sikertelen utóparancs után ez a beállítás engedi a későbbi utóparancsokat futni, de a teljes futás így is sikertelen. Alapértelmezés szerint az elő- vagy utóparancsok sorozata a hibánál megáll. |
| `required_mount`, `sentinel` | Opcionális útvonal és leképezés | Feladatszinten a tükrözés célját védik. Ha a forrás és az archívum külön külső lemezen van, add meg a védelmet külön a forrás leképezésében és az `archive` alatt. A mezők helyi másolatoknál is használhatók. A csatolási mezők leírása alább található. |
| `sync`, `archive` | Leképezések, opcionálisak | A `sync` a tükrözést szabályozza, az `archive` a korábbi állapotok mentését teszi lehetővé. Ha kihagyod őket, az örökölt vagy beépített beállítások érvényesek. Az egyes beágyazott mezőket külön is felülírhatod. |
| `copies` | Lista, `[]` | Adj meg egy helyi SSD-t vagy távoli SSH-célt, ha minden kész archívumról további másolatot szeretnél. Nem üres listához `archive.enabled: true` szükséges. Üres listánál bekapcsolt archiválás esetén csak az elsődleges archívum készül el. |

### Szinkronizálási, archiválási és másolási mezők

| Mező | Típus és alapérték | Mikor állítsd be és mi történik |
| --- | --- | --- |
| `sync.delete` | Logikai érték, `false` | Állítsd `true` értékre, ha a forrásban törölt fotót a hozzá tartozó tüköralkönyvtárból is törölni szeretnéd. Az alapértelmezett `false` értékkel a tükrözött másolat megmarad. A tervezett törlések előnézetéhez használd a `--dry-run` kapcsolót. |
| `sync.min_free_space_mb` | Egész szám 0–1000000000, `1024` | A `2048` értékkel a tükör frissítése legalább 2 GiB szabad hellyel indulhat el. Az alapérték 1024 MiB. A `0` kikapcsolja a minimális bájttartalékot, de a jelentett szabad inode-ok ellenőrzése megmarad. |
| `sync.hardlinks` | Logikai érték, `false` | Állítsd `true` értékre, ha a forrásban több név ugyanarra az inode-ra mutat, és a hard linkeket a tükörben is meg szeretnéd őrizni. Ez az egyes könyvtárátviteleken belül működik. Alapértelmezés szerint az rsync külön fájlként másolhatja őket. |
| `sync.acls` | Logikai érték, `false` | A `true` érték megőrzi például egy megosztott könyvtár név szerint megadott felhasználói vagy csoportjogosultságait. Bekapcsolva az rsync és az archiválás is kezeli az ACL-eket. Alapértelmezés szerint az rsync a szokásos jogosultsági biteket őrzi meg, a forrás kiterjesztett ACL-jeinek másolása kimarad. |
| `sync.xattrs` | Logikai érték, `false` | Állítsd `true` értékre, ha egy alkalmazás kiterjesztett attribútumokban tárol metaadatokat, például `user.comment` néven. Az rsync és az archiválás ilyenkor megőrzi az xattr-adatokat, ha a fájlrendszer és a jogosultságok ezt lehetővé teszik. Alapértelmezés szerint az rsync kihagyja a forrás kiterjesztett attribútumait. |
| `archive.enabled` | Logikai érték, `false` | Egy napi dokumentummentésnél állítsd `true` értékre, ha a tegnapi verziót a tükör mai frissítése után is vissza szeretnéd állítani. Minden sikeres archiválás tömörített pillanatképet ad a tükör kiválasztott útvonalairól. Alapértelmezés szerint csak a tükör készül. |
| `archive.directory` | Abszolút útvonal a gazdagépen, automatikusan meghatározott | Használd például a `/srv/archives/photos` útvonalat, ha az archívumokat a tükörtől eltérő írható bind csatoláson tárolnád. A könyvtár a tükör és a források gyökerén kívül legyen. Ha kihagyod, bekapcsolt archiválás mellett az útvonal `<destination>.archives/<job-name>`. |
| `archive.force` | Logikai érték, `false` | Állítsd `true` értékre, ha egy előkészített, írható fájlrendszeren automatikusan hoznád létre az archívumkönyvtárat. A csatolás és a jelzőfájl ellenőrzése továbbra is érvényes. Alapértelmezés szerint az archiválás meghiúsul, ha a könyvtár hiányzik. |
| `archive.format` | Szöveg, `tar.gz` | Add meg a `tar.gz` értéket, ha egyértelműen jelezni szeretnéd a feladatban a visszaállításhoz használandó formátumot. Ez az egyetlen támogatott érték. Kihagyva ugyanilyen gzip-pel tömörített tar archívum készül. |
| `archive.retention_count` | Egész szám 0–100000, `5` | Napi feladatnál a `7` érték hét kész elsődleges archívumot tart meg a sikeres takarítás után. A beállítás darabszámot ad meg, így kimaradt futások esetén hét napnál hosszabb időszakot is lefedhet. Az alapérték öt, a `0` mindent megtart. |
| `archive.min_free_space_mb` | Egész szám 0–1000000000, a feladat tényleges szinkronizálási tartaléka | A `4096` érték legalább 4 GiB szabad helyet követel az archívum kötetén a tömörítés előtt. Ha kihagyod, a feladat tényleges `sync.min_free_space_mb` értéke érvényes. |
| `copies[].name` | Szöveg, másolatonként kötelező | Az `offsite` név azonosíthatja a távoli másolatot az állapotjelentésekben és a hibaüzenetekben. A név ugyanazokat a szabályokat követi, mint a feladatnév, és a feladaton belül egyedi. |
| `copies[].destination` | Szöveg, másolatonként kötelező | A `/mnt/backup-ssd/photos` második helyi lemezt, a `backup@vault:/srv/archives/photos` távoli SSH-célt ad meg. Minden másolatnak saját cél kell. |
| `copies[].force` | Logikai érték, `false` | Állítsd `true` értékre, ha a mentés létrehozhatja a hiányzó könyvtárat egy előkészített helyi másolati lemezen. Alapértelmezés szerint a másolat meghiúsul, ha a helyi könyvtár hiányzik. SSH-másolatnál hagyd ki a mezőt, és hozd létre előre a könyvtárat a távoli gépen. |
| `copies[].retention_count` | Egész szám 0–100000, `5` | A `14` érték olyan távoli célon hasznos, ahol az elsődleges archívumnál több verzió is elfér. A megőrzés célonként független. Alapértelmezés szerint öt kész másolat marad, a `0` mindet megtartja. |
| `copies[].min_free_space_mb` | Egész szám 0–1000000000, a feladat tényleges szinkronizálási tartaléka | A `2048` érték az új archívum méretén felül 2 GiB szabad helyet követel meg a másolati célon. Kihagyva a feladat tényleges szinkronizálási tartalékát használja. |
| `copies[].connect_timeout_seconds` | Egész szám 1–300, `10` | SSH-nál a `30` érték több időt ad egy lassú távoli kapcsolat létrehozására. Az alapértelmezett kapcsolódási időkorlát 10 másodperc. |
| `copies[].transfer_timeout_seconds` | Egész szám 1–86400, `3600` | SSH-nál a `7200` érték legfeljebb két órát ad egy nagy archívum feltöltésére. Az egyórás alapértelmezett korlát külön-külön vonatkozik a feltöltésre, a távoli előzetes ellenőrzésre, az eredmény ellenőrzésére és a megőrzési műveletekre. |
| `required_mount` | Abszolút útvonal a gazdagépen, nincs megadva | Add meg a `/mnt/backup-ssd` útvonalat, ha a helyi másolatnak az oda csatolt SSD-re kell kerülnie. A mentés elutasítja az útvonalat, ha a pontos csatolási pont nem érhető el. Dockerben adj meg jelzőfájlt is. A mező kihagyásakor a mentés továbbra is ellenőrzi, hogy melyik csatolás fedi az útvonalat, a külön beállított jelzőfájl pedig továbbra is azonosíthatja a fájlrendszert. |
| `sentinel.path`, `sentinel.value` | Abszolút fájlútvonal a gazdagépen és nem üres szöveg, jelzőfájl használatakor mindkettő kötelező | A `sentinel: {path: /mnt/backup-ssd/.volume-id, value: ssd-01}` azonosítja a kiválasztott lemezt. A normál fájl ugyanazon a csatoláson, az írható mentési könyvtárakon kívül legyen, és az elvárt értéket tartalmazza, a végén opcionális sortöréssel. Jelzőfájl nélkül a közvetlen Linux-futtatás még ellenőrizni tudja a pontos `required_mount` értéket. Dockerben a megadott `required_mount` mellé kötelező a jelzőfájl. |

Ha mindkét csatolásvédelmi beállítást kihagyod, a rendszerlemez egy közönséges könyvtára akkor is átmehet a szokásos fájlrendszer-ellenőrzéseken, ha a külső meghajtó nincs csatlakoztatva.

A helyi adatútvonalak a csatolt könyvtárfán belül abszolútak. Szóköz szerepelhet bennük, `.` és `..` elem nem. A mentés normalizálja a többszörös és záró perjeleket. A fájlrendszer gyökere adatútvonalként nem adható meg. A helyi céloknak létezniük kell, kivéve, ha a saját beállításuk engedélyezi a létrehozásukat. A forrásfájloknak és -könyvtáraknak a szinkronizálás előtt létezniük kell. Az írható gyökérkönyvtárak még letiltott feladatoknál sem fedhetik át egymást. Több feladat használhatja ugyanazt a forrást, ha egyik sem ír rá.

### MQTT-mezők

| Mező | Típus és alapérték | Mikor állítsd be és mi történik |
| --- | --- | --- |
| `mqtt.enabled` | Logikai érték, `false` | Állítsd `true` értékre, ha a mentési állapotot egy kezelőfelületnek, például a Home Assistantnak elküldenéd. Alapértelmezés szerint a szolgáltatás helyben rögzíti az állapotot, MQTT-üzenetek küldése nélkül. |
| `mqtt.host` | Szöveg, bekapcsolt MQTT-nél kötelező | Add meg a kiszolgáló nevét, például `mqtt.example.net`, vagy az IP-címét. A jelentések erre az MQTT-kiszolgálóra kerülnek. Kikapcsolt MQTT-nél kihagyható. |
| `mqtt.port` | Egész szám 1–65535, `1883` vagy TLS-nél `8883` | Adj meg például `2883` értéket, ha a helyi kiszolgáló azon figyel. Kihagyva a szolgáltatás titkosítatlan kapcsolathoz 1883-at, TLS-hez 8883-at használ. A 8883-as porthoz `mqtt.tls.enabled: true` kell. |
| `mqtt.topic` | Szöveg, `/backup/<name>` | A `backup/homelab` előtaggal egy meglévő feliratkozáshoz igazíthatod a jelentéseket. Az előtag legyen nem üres, MQTT-helyettesítő karakterek és záró perjel nélkül. Ha kihagyod, a szolgáltatás a telepítés `name` értékéből képezi. |
| `mqtt.retain` | Logikai érték, `true` | Hagyd bekapcsolva, ha az újracsatlakozó kezelőfelületnek rögtön meg kell kapnia a legutóbbi feladatonkénti és összesített jelentéseket. A `false` érték mellett a szolgáltatás az új jelentéseket nem jelöli meg megőrzésre. A korábban megtartott üzenetek a kiszolgálón maradnak. |
| `mqtt.qos` | Egész szám 0–2, `1` | Az alapértelmezett `1` legalább egyszeri kézbesítést kér, ezért előfordulhatnak ismétlődő üzenetek. Használj `0`-t olyan tesztfelülethez, ahol belefér egy-egy kimaradó frissítés, vagy `2`-t, ha ezen az MQTT-kapcsolaton pontosan egyszeri kézbesítést kérsz több protokollüzenet árán. |
| `mqtt.username_env`, `mqtt.password_env` | Környezeti változók nevei, nincsenek megadva | Használd a `BACKUP_MQTT_USERNAME` és `BACKUP_MQTT_PASSWORD` neveket, ha a telepítés a folyamat környezetében adja át a hitelesítő adatokat. A mezők a változók nevét tartalmazzák. Ha egy hitelesítő adathoz egyik forrást sem állítod be, a kliens kapcsolódáskor nem küldi el az adott adatot. Jelszóhoz felhasználónév is kell. |
| `mqtt.username_file`, `mqtt.password_file` | Abszolút útvonalak a gazdagépen, nincsenek megadva | Használj például `/srv/docker-backup-secrets/mqtt-user` és `/srv/docker-backup-secrets/mqtt-password` útvonalat, ha az adatokat privát, egysoros fájlokként csatolod. Hitelesítő adatonként legfeljebb egy forrást válassz. Ha sem fájlt, sem változót nem adsz meg, a kliens kapcsolódáskor nem küldi el az adott adatot. |
| `mqtt.timeout_seconds` | Egész szám 1–60, `5` | Állítsd `10` értékre, ha a lassú kiszolgálónak több idő kell a jelentés nyugtázásához. Egy szokásos közzétételi kísérlet alapértelmezés szerint öt másodpercet kap. Az ismételt indítás eseményeire legfeljebb két másodperc jut. |
| `mqtt.attempts` | Egész szám 1–5, `2` | A `3` érték több próbálkozást ad a szokásos állapotjelentésekhez akadozó hálózaton. Az alapérték jelentésenként két kísérlet. Az ismételt indítás eseményét a mentés egyszer próbálja elküldeni. |
| `mqtt.tls.enabled` | Logikai érték, `false` | A `true` érték TLS-es kiszolgálói végponthoz titkosítja a jelentéseket és a hitelesítő adatokat, valamint ellenőrzi a kiszolgáló azonosságát. Alapértelmezés szerint az MQTT-kapcsolat titkosítatlan. |
| `mqtt.tls.ca_file` | Abszolút útvonal a gazdagépen, nincs megadva | Adj meg PEM-csomagot, például `/srv/docker-backup-secrets/broker-ca.pem` útvonalon, ha a kiszolgáló saját hitelesítésszolgáltatót használ. Ehhez TLS szükséges. Kihagyva a TLS a rendszer megbízható tanúsítványait használja. |

### Környezeti változók

| Változó | Alapérték | Mikor állítsd be és mi történik |
| --- | --- | --- |
| `HOST_ROOT` | `/host` | Közvetlen Linux-futtatáshoz állítsd be a `HOST_ROOT=''` értéket, hogy a `/srv/photos` a gazdagép `/srv/photos` útvonalára mutasson. Alapértelmezés szerint a folyamat ugyanezt a YAML-útvonalat a `/host` alatt keresi. |
| `BACKUP_HOST_ROOT` | `/` | A Compose `.env` fájljában a `BACKUP_HOST_ROOT=/mnt` csak ezt a meglévő könyvtárfát adja át a konténernek. A YAML-beli `/srv/photos` ekkor a gazdagép `/mnt/srv/photos` útvonalára mutat. Ha kihagyod, az alapértelmezett Compose-fájl a gazdagép `/` könyvtárát adja át. |
| `BACKUP_CONFIG` | `/app/config.yaml` | Használd a `BACKUP_CONFIG="$PWD/config.yaml"` értéket, ha közvetlenül Linuxon futtatsz, és a konfiguráció a klónozott tárolóban van. Az alapérték a konténer útvonala. A parancssori `--config` felülírja. |
| `BACKUP_STATE_DIR` | `/app/state` | Közvetlen futtatáskor a `BACKUP_STATE_DIR="$HOME/.local/state/docker-backup/state"` a mentést futtató felhasználó saját könyvtárába helyezi a zárolásokat, a jelentéseket és az alapértelmezett futási naplókat. A könyvtár tulajdonosa a mentést futtató felhasználó legyen. A Compose az alapértelmezett útvonalra csatolja a névvel ellátott állapotkötetet. |
| `BACKUP_RUN_DIR` | `/app/run` | Közvetlen ütemezett futtatáshoz használhatod a `BACKUP_RUN_DIR="$HOME/.local/state/docker-backup/run"` értéket. Az ütemező itt tárolja privát, írható helyen a konfiguráció pillanatképét, a crontabot, a folyamatazonosítót és a zárolást. Az útvonal legyen külön a `BACKUP_STATE_DIR` könyvtártól. A szolgáltatás alapértelmezés szerint az `/app/run` útvonalat használja. |
| `TZ` | `UTC`, ha hiányzik | Állítsd be a `TZ=Europe/Budapest` értéket a folyamat környezetében, ha ezt szeretnéd tartalék időzónának. A YAML-ban megadott `timezone` elsőbbséget élvez. Ha egyik sincs megadva, az ütemezés és az időbélyegek UTC-t használnak. |
| Az `mqtt.*_env` mezőkben megadott nevek | Nincsenek megadva | Ha a YAML hivatkozik rájuk, adj át egysoros hitelesítő adatokat például a `BACKUP_MQTT_USERNAME` és a `BACKUP_MQTT_PASSWORD` változóban. Egy beállított, de hiányzó vagy üres változó miatt az MQTT-közzététel meghiúsul. |

Az egyedi elő- és utóparancsok öröklik a folyamat környezetét. Csak azokat a változókat add át, amelyekre a szolgáltatásnak és ezeknek a parancsoknak szükségük van.

## Parancssor és napi használat

```bash
docker compose up -d
docker compose down
docker compose restart backup
docker compose logs -f backup
docker compose exec backup backup --validate
docker compose exec backup backup --list-jobs
docker compose exec backup backup --job documents
docker compose exec backup backup --all
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --all --dry-run
docker compose exec backup backup --config /app/config.yaml --validate
docker compose run --rm backup backup --all
```

A parancssor részleteiért használd a `backup --help` és a `backup --version` parancsot. A `--validate` ellenőrzi a YAML-t és az összes ütemezést. A csatolások, a források és célok tényleges elérhetősége, valamint a szabad hely ellenőrzése rendes futáskor vagy próbaüzemben történik. Futó szolgáltatásnál a `docker compose exec` segítségével a kézi futtatás és a felsorolás az ellenőrzött konfigurációs pillanatképet használja. Leállított ütemezőnél a `docker compose run --rm` friss konténert indít, és az aktuális konfigurációt tölti be. A `--all` sorban futtatja az engedélyezett feladatokat, és hiba után is folytatja a többi feladattal.

| Kód | Jelentés |
| --- | --- |
| 0 | Minden megkísérelt művelet sikeres, vagy a `--all` futásnál nincs engedélyezett feladat. |
| 1 | Egy kötelező művelet meghiúsult. |
| 2 | Érvénytelen konfiguráció, argumentum, függőség vagy futtatási beállítás. |
| 3 | Az elsődleges mentés elkészült, de egy előparancs hibája után folytatódott, vagy másolási, illetve megőrzési hiba történt. |
| 4 | A kézi indítás kimaradt, mert a feladat le van tiltva, már fut, vagy várakozik. |
| 130 / 143 | Közvetlen megszakítás SIGINT / SIGTERM jelzéssel. |

A `--all` a kilépési kódokat 1, 2, 3, 4 sorrendben részesíti előnyben. Az ütemezett ismételt indítások kimaradását a szolgáltatás naplózza, és 0-val lép ki, hogy a szándékos kihagyás ne jelentsen ütemezési hibát. A próbaüzem az rsync saját próbaüzemét használja, ha a cél szülőkönyvtára létezik. Megjeleníti az ellenőrzött útvonalakat, a kitakart tényleges konfigurációt, a változások tételes listáját, a tervezett archívumokat, a másolati célokat és a helyi megőrzési szabály alapján törölhető archívumokat. Az elő- és utóparancsok, az MQTT, a rendes futási napló és az állapot frissítése kimarad. Ha a szülőkönyvtár hiányzik, vagy a kihagyott előparancs hozná létre a forrást, a becslés hiányos lehet. A távoli ellenőrzések és a távoli megőrzési szabály alkalmazása a tényleges futásra marad. A próbaüzem nem kér futási zárolást, így olyan tükröt is vizsgálhat, amelyet egy tényleges futás éppen módosít.

Új telepítéshez vagy a tároló frissítése utáni újraépítéshez futtasd a `docker compose up -d --build` parancsot. Induláskor a szolgáltatás ellenőrzi a konfigurációt. A fenti kézi parancsokkal megvizsgálhatod a futás eredményét és keresheted a hibákat. A konténer újralétrehozásakor tartsd meg ugyanazt a Compose-projektet, a névvel ellátott állapotkötetet és a gazdagép csatolásait. A `docker compose down` megtartja a névvel ellátott állapotkötetet. A `-v` kapcsolóval a kötet és a feladatok futási előzményei törlődnek. A gazdagép bind csatolásain tárolt mentések és naplók megmaradnak a konténer eltávolítása és újralétrehozása után.

## Naplók és a konténer állapota

Minden futás privát `<job>_<run-id>.log` fájlt ír alapértelmezés szerint a `BACKUP_STATE_DIR/logs` könyvtárba, vagy az általad megadott, meglévő `logging.directory` útvonalra. A folyamat az eseményeket és a parancsok kimenetét a konténer naplózási illesztőprogramjának is elküldi. A naplóban szerepel a helyi idő az UTC-eltolással, a súlyosság, a feladat, a művelet és szükség esetén a hibakód. A naplótakarítás a mentésektől függetlenül, naponta éjfélkor fut. A fájlok módosítási idejét veszi alapul, és kihagyja az aktív, zárolt naplókat, a szimbolikus linkeket és a szolgáltatás futási névformátumától eltérő fájlokat. A Compose az alkalmazás takarításától függetlenül forgatja a saját JSON-naplóit 10 MB-os mérethatárral, legfeljebb három fájlt megtartva.

A konténer állapotellenőrzése az ütemező folyamatát, annak konfigurációs pillanatképét és crontabját, valamint az állapotkönyvtárakat vizsgálja. A konténer állapotát a `docker compose ps`, a mentések eredményeit a `docker compose exec backup backup --list-jobs` paranccsal nézheted meg. Egy sikertelen mentési feladat mellett az elindult ütemező állapotellenőrzése még sikeres lehet.

## MQTT-monitorozás

Olyan MQTT-kiszolgálót használj, amelyet a konténer már elér. Az alábbi mezőket egy teljes mentési konfigurációhoz add hozzá.

```yaml
mqtt:
  enabled: true
  host: mqtt.example.net
  topic: backup/demo
  username_env: BACKUP_MQTT_USERNAME
  password_env: BACKUP_MQTT_PASSWORD
  qos: 1
  retain: true
  tls:
    enabled: true
```

A környezeti változók értékeit a Compose-példa privát `.env` fájljában add meg, vagy csatolj egysoros titokfájlokat, és használd a hozzájuk tartozó `*_file` mezőket. Az MQTT-kiszolgálón adj közzétételi jogot a felhasználónak a kiválasztott témaelőtagra. A TLS a konténerképen elérhető gyökértanúsítványok alapján ellenőrzi a kiszolgáló tanúsítványát, ha nem adsz meg `ca_file` értéket. TLS esetén az alapértelmezett port 8883. Szükség esetén külön állíts be másik portot. A szolgáltatás ideiglenes, privát Mosquitto-klienskonfigurációkat használ, így a hitelesítő adatok nem kerülnek a közzétételi parancs argumentumai közé.

| Téma | Tartalom |
| --- | --- |
| `backup/demo/jobs/documents` | A dokumentummentés legutóbbi futásközi vagy végleges jelentése. |
| `backup/demo/status` | Az összes engedélyezett feladatról szóló legfrissebb ismert jelentés összesítése. |
| `backup/demo/events/documents` | Ismételt indításnál küldött `skipped` események, amelyeket a kiszolgáló nem tárol. |

Ha egy külső meghajtó nem érhető el, a részleges futás például ilyen állapotüzenetet ad.

```json
{
  "name": "monitoring",
  "job": "documents",
  "status": "partial",
  "started_at": "2026-11-29T03:00:00+01:00",
  "finished_at": "2026-11-29T03:04:32+01:00",
  "last_success_at": "2026-11-28T03:03:50+01:00",
  "duration_seconds": 272,
  "archive_size_bytes": 2587713536,
  "archive_duration_seconds": 81,
  "free_space_bytes": 152471339008,
  "errors": [
    {"code": "MOUNT_NOT_AVAILABLE", "stage": "copies/external", "message": "Required mount is unavailable"}
  ],
  "copies": [{"name": "external", "status": "failed"}]
}
```

A `running` a zárolás és a naplózás elindítása után jelenik meg. A `success` minden kötelező művelet sikerét jelzi. A `partial` sikeres elsődleges mentést jelent, amely mellett egy előparancs folytatható hibája, másolási vagy megőrzési hiba történt. A `failed` egy kötelező művelet hibáját jelzi. A `skipped` az eseménytémán jelzi az ismételt indítás kihagyását, miközben a feladat tárolt jelentése megmarad. Egy letiltott feladat közvetlen indítását a parancssor kihagyásként jelzi. A másolatok állapota `success`, `failed` vagy `retention_failed` lehet. A hiányzó mérőszámokhoz JSON `null` érték tartozik. A szabad hely az elsődleges fájlrendszeren végzett előzetes mérést mutatja. Az archiválás időtartama az előkészítést és az ellenőrzést méri. A `last_success_at` csak teljes siker esetén frissül.

Az összesített állapot `running`, ha bármelyik feladat fut. Egyébként `failed`, ha bármelyik feladat legutóbbi futása sikertelen, és `partial`, ha bármelyiké részleges. Ha minden engedélyezett feladat sikeres, az összesítés `success`. A többi állapot `pending`. A futási rekorddal még nem rendelkező feladatok `never_run` értékkel jelennek meg. Az állapot és az utolsó sikeres futás időpontja az állapotköteten marad meg. A jelentések elavulhatnak, ha az MQTT-kiszolgáló nem volt elérhető, vagy a konténer futása megszakadt. A közzétevő rövid ideig élő kapcsolatokat nyit. Nem küld online állapotüzenetet, és nem állít be Last Will témát.

A tárolt üzeneteket megfelelő jogosultságú kliensről a `mosquitto_sub` paranccsal nézheted meg. A példa privát Mosquitto-kliensbeállítási fájlt használ a 2.0-s vagy újabb kliens szokásos konfigurációs helyén.

```bash
client_dir=$(mktemp -d)
read -r -p 'Broker hostname: ' broker
read -r -p 'MQTT user: ' mqtt_user
read -r -s -p 'MQTT password: ' mqtt_password
printf '\n'
(umask 077; printf '%s %s\n' '-u' "$mqtt_user" '-P' "$mqtt_password" > "$client_dir/mosquitto_sub")
unset mqtt_password
XDG_CONFIG_HOME="$client_dir" mosquitto_sub -h "$broker" -p 8883 \
  --cafile /etc/ssl/certs/ca-certificates.crt -q 1 -v -t 'backup/demo/#' -W 10
rm -- "$client_dir/mosquitto_sub"
rmdir -- "$client_dir"
```

Titkosítatlan tesztkiszolgálónál használd az 1883-as portot, és hagyd el a CA-kapcsolót. Közzétételi hiba esetén a szolgáltatás korlátozott számban újrapróbálkozik és naplózza a figyelmeztetést. Az adatmentési műveletek és az állapotfrissítések folytatódnak. A feladat állapotüzeneteiben szereplő hibakódok a `SOURCE_NOT_FOUND`, `SOURCE_NOT_MOUNTED`, `DESTINATION_NOT_WRITABLE`, `DESTINATION_NOT_MOUNTED`, `MOUNT_NOT_AVAILABLE`, `INSUFFICIENT_SPACE`, `PRE_COMMAND_FAILED`, `POST_COMMAND_FAILED`, `COMMAND_TIMEOUT`, `RSYNC_FAILED`, `ARCHIVE_FAILED`, `ARCHIVE_VERIFICATION_FAILED`, `COPY_FAILED`, `REMOTE_UNREACHABLE`, `RETENTION_FAILED`, `JOB_INTERRUPTED` és `INTERNAL_ERROR`. Az ismételt indítás eseménye `JOB_ALREADY_RUNNING` kódot kap. Érvénytelen indulási konfigurációnál a `CONFIG_INVALID` a szabványos hibakimenetre kerül, mert ekkor még nincs megbízható MQTT-konfiguráció.

## Home Assistant

Kapcsold a Home Assistant MQTT-integrációját ugyanahhoz az MQTT-kiszolgálóhoz, majd illeszd be az [érzékelők és automatizálások példáját](examples/home-assistant/home-assistant.yaml) a [telepítési útmutató](examples/home-assistant/README.md) szerint. Ha a jelenlegi konfigurációd külön automatizálási fájlt használ, a lista bejegyzéseit abba illeszd be. Igazítsd a témákat a projekt `mqtt.topic` értékéhez, és ellenőrizd az entitásazonosítókat a **Developer Tools → States** (Fejlesztői eszközök → Állapotok) nézetben. [Home Assistant MQTT-beállítás](https://www.home-assistant.io/integrations/mqtt/) · [MQTT-érzékelő beállítása](https://www.home-assistant.io/integrations/sensor.mqtt/)

A példa megjeleníti a feladat állapotát, az utolsó sikeres és az utolsó tényleges futást, az időtartamot, az archívum méretét, a szabad helyet, a hibákat és az összesített állapotot. Sikertelen és részleges futáskor értesítést küld, külön üzenettel a helyhiányra, a csatolási és SSH-hibákra. Egy külön ellenőrzés jelzi, ha egy napi feladatnál 26 órája nem volt teljesen sikeres futás. Az időtartamot az ütemezéshez és a rendelkezésre álló helyreállítási időhöz igazítsd. Szükség szerint adj hozzá érzékelőket és automatizálásokat a többi feladathoz is. [Home Assistant MQTT-eseményadatok](https://www.home-assistant.io/docs/automation/trigger-data/)

## Mentések visszaállítása

Hozz létre egy külön visszaállítási könyvtárat, ellenőrizd a visszaállított adatokat és jogosultságokat, majd dönts arról, mikor kerüljenek vissza használatba. Az élő útvonalra visszaállítás felülírhat meglévő fájlokat. Az alkalmazást az adatok cseréje előtt szükség szerint állítsd le, vagy függeszd fel az írásait. Az ellenőrzéshez csak az ahhoz szükséges jogosultságokat használd. A végleges visszaállításhoz biztosítsd a megfelelő felhasználói azonosítót és fájlrendszer-jogosultságokat.

### Tükör

Ezek a parancsok először egy fájlt, majd egy teljes könyvtárat állítanak vissza a gyors kezdés opcionális próbakörnyezetéből.

```bash
restore_dir=$(mktemp -d)
mirror="$PWD/demo-host/srv/docker-backup-demo/backups/documents/srv/docker-backup-demo/source"
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cp --preserve=timestamps -- "$mirror/hello.txt" "$restore_dir/file/"
sudo rsync -a --numeric-ids -- "$mirror/" "$restore_dir/tree/"
sudo cmp -- "$restore_dir/file/hello.txt" "$restore_dir/tree/hello.txt"
```

A rövid útvonal-elrendezésnél egyetlen forráskönyvtár a `<destination>/<basename>` útvonalon jelenik meg. Éles visszaállításnál add meg az rsync megfelelő kapcsolóit az ACL-ekhez, a kiterjesztett attribútumokhoz és a hard linkekhez, ha a mentés megőrizte ezeket.

### Helyi vagy távoli archívum

Listázd az elérhető archívumokat, és válassz ki egy konkrét fájlt. Távoli másolatnál az SSH-alias beállítása után a `remote-backup` példa könyvtárából futtasd az alábbiakat. Illeszd be az első parancs által kiírt teljes útvonalat.

```bash
docker compose run --rm backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes \
  backup@backup-server 'find /srv/docker-backup/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
read -r -p 'Remote archive path: ' remote_archive
remote_restore=$(mktemp -d)
docker compose run --rm -T -v "$remote_restore:/restore" backup \
  scp -o BatchMode=yes -o StrictHostKeyChecking=yes "backup@backup-server:$remote_archive" /restore/
printf 'Downloaded archive: %s/%s\n' "$remote_restore" "${remote_archive##*/}"
```

A lemezen lévő archívumhoz vagy a letöltött másolathoz használd az alábbi parancsokat. Az egyedileg kicsomagolandó elem relatív útvonalát pontosan a listából vedd át, kezdő perjel nélkül. Az utolsó kicsomagolás külön könyvtárban hozza létre a teljes archívum relatív könyvtárfáját.

```bash
read -r -p 'Local archive path: ' archive
sudo gzip -t -- "$archive"
sudo tar -tzf "$archive"
read -r -p 'One member to extract: ' member
restore_dir=$(mktemp -d)
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cat -- "$archive" | tar -xz --no-same-owner -C "$restore_dir/file" -- "$member"
sudo cat -- "$archive" | tar -xz --no-same-owner -C "$restore_dir/tree"
find "$restore_dir" -type f
```

Használj privát, üres könyvtárat. A visszaállított tartalom megnyitása előtt vizsgáld meg a szimbolikus linkeket. A parancsok a tömörítést és az archívum szerkezetét ellenőrzik. Ha lehetséges, a tartalmat egy külön forrásból származó ismert ellenőrzőösszeggel vagy alkalmazásszintű visszaállítással is vizsgáld meg. A tulajdonos és az ACL-ek visszaállításához megfelelő jogosultság és ezeket támogató fájlrendszer kell.

### SQL-export

Válassz kompatibilis adatbázis-verziót és egy eldobható vagy üres céladatbázist. Az import végrehajtja az exportban lévő SQL-utasításokat, amelyek lecserélhetik a meglévő objektumokat és adatokat, különösen az összes adatbázist tartalmazó exportnál. MariaDB vagy MySQL esetén készíts elő egy megfelelő jogosultságú, privát kliensbeállítási fájlt a visszaállítási konténer `/run/secrets/restore.cnf` útvonalán. PostgreSQL-hez szükség van a céladatbázisra és az exportban hivatkozott szerepkörökre, bővítményekre és táblaterekre. A hitelesítést a visszaállítási környezetben állítsd be, így a parancsban nem kell jelszót megadnod. A visszaállítandó export kiválasztása után futtasd az adatbázisodhoz tartozó parancsot.

```bash
read -r -p 'Restored backup.sql path: ' dump
read -r -p 'Target restore container (MariaDB/MySQL/PostgreSQL): ' target
# MariaDB
docker exec -i "$target" mariadb --defaults-extra-file=/run/secrets/restore.cnf < "$dump"
# MySQL
docker exec -i "$target" mysql --defaults-extra-file=/run/secrets/restore.cnf < "$dump"
# PostgreSQL, in a container configured with these connection variables
docker exec -i --user postgres "$target" sh -eu -c \
  'user=${POSTGRES_USER:-postgres}; exec psql --no-password -v ON_ERROR_STOP=1 -U "$user" --dbname "${POSTGRES_DB:-$user}"' < "$dump"
```

SQLite esetén új fájlba állítsd vissza az adatbázist.

```bash
read -r -p 'Restored SQLite backup.sql path: ' dump
restore_dir=$(mktemp -d)
sqlite3 -batch -bail "$restore_dir/application.db" < "$dump"
sqlite3 "$restore_dir/application.db" 'PRAGMA integrity_check;'
```

A visszaállított környezetben ellenőrizd a táblákat, a rekordok számát és az alkalmazás működését. Az alkalmazásszintű visszaállítási próba igazolja, hogy az exportból használható adatbázis nyerhető vissza.

## Hibaelhárítás

Először nézd meg a `docker compose ps`, a `docker compose logs --tail=100 backup` és a `docker compose exec backup backup --list-jobs` kimenetét. Ha a szolgáltatás áll, használd a `docker compose run --rm backup backup --validate` parancsot.

| Tünet vagy kód | Hiba megállapítása és elhárítása |
| --- | --- |
| A konténer nem indul | Olvasd el a `docker compose up` kimenetét. Ellenőrizd, hogy a `config.yaml` és a `BACKUP_HOST_ROOT` által kijelölt könyvtár létezik. Külön bind csatolásoknál nézd meg mindegyik pontos gazdagépi útvonalát. A `CONFIG_INVALID` okát a `docker compose logs backup` és szükség esetén a `backup --validate` segít megtalálni. |
| Érvénytelen cron vagy hiányzó feladat | A `--list-jobs` segítségével ellenőrizd a feladat `schedule` és `enabled` értékét. A YAML cron kifejezését öt mezővel és idézőjelben add meg. Ellenőrizd az időzónát, majd érvényes konfigurációval indítsd újra a szolgáltatást. Az aktív crontab az `/app/run/crontab` útvonalon található. |
| `SOURCE_NOT_FOUND` | Ellenőrizd az eredeti útvonalat az `ls -ld` paranccsal és a hozzá tartozó konténerbeli útvonalat is, például a `docker compose exec backup ls -ld /host/srv/photos` paranccsal. Ha a fájlt előparancs készíti, nézd meg a kimenetét és kilépési kódját. |
| `DESTINATION_NOT_FOUND` | Hozd létre a könyvtárat a feloldott gazdagépi útvonalon, vagy az adott helyi célnál állítsd be a `force: true` értéket. A külön beállított naplókönyvtárnak mindenképpen léteznie kell. |
| `SOURCE_NOT_MOUNTED` vagy `DESTINATION_NOT_MOUNTED` | Nézd meg, melyik csatolás fedi a naplóban jelzett útvonalat, például a `docker compose exec backup findmnt -T /host/srv/photos` paranccsal. Ellenőrizd a bind csatolások célját, a `HOST_ROOT` értékét és a szimbolikus linkeket. A csatolások javítása után hozd létre újra a konténert. |
| `DESTINATION_NOT_WRITABLE` | A gazdagépen ellenőrizd a `findmnt` által mutatott csatolási beállításokat, a futtató felhasználó azonosítóját és a könyvtár tulajdonosát. A mentés akkor is elutasít egy tükörbeli útvonalat, ha annak típusa eltér a forrásétól. Újrapróbálkozás előtt készíts elő megfelelő, írható útvonalat. |
| `MOUNT_NOT_AVAILABLE` | A gazdagépen ellenőrizd a külső meghajtót a `findmnt --mountpoint /mnt/backup-ssd` paranccsal. Nézd meg a jelzőfájl tartalmát és a konténer számára látható csatolást. Újracsatolás után hozd létre újra a konténert. Beágyazott csatolási hiba esetén szűkebb, átfedésmentes útvonalakat adj meg. |
| `INSUFFICIENT_SPACE` | A célon futtasd a `df -h` és a `df -i` parancsot. Szabadíts fel helyet, válassz nagyobb fájlrendszert, vagy tudatosan módosítsd a beállított tartalékot. A korábbi archívumok elérhetők maradnak. |
| `RSYNC_FAILED` | Olvasd el az átvitel kilépési kódját és tételes kimenetét a feladat naplójában. Vizsgáld meg a fájlrendszer-jogosultságokat, a szükséges funkciók támogatását és a forrás futás közbeni változásait. A 23-as vagy 24-es kód okát derítsd ki, majd indíts új futást. |
| Váratlan könyvtárszerkezet | Vesd össze a `sources`, `destination` és `preserve_path` értékeit [a tükör szerkezetével](#a-tükör-szerkezete-és-a-kizárások). A régi fájlok törlése előtt nézd át a próbaüzem kimenetét, és ellenőrizd az új elrendezést. |
| `ARCHIVE_FAILED` vagy `ARCHIVE_VERIFICATION_FAILED` | Nézd meg a GNU tar vagy a gzip kimenetét, a szabad helyet és az archívumkönyvtárat. A meglévő kész archívumokat a `gzip -t` és a `tar -tzf` paranccsal ellenőrizheted. |
| SSH-hitelesítési vagy kiszolgálókulcs-hiba | Futtasd a [távoli mentés példájában](examples/remote-backup/README.md) lévő, szigorú kulcsellenőrzést használó kapcsolati próbát. Ellenőrizd, hogy a kulcs a mentésre kijelölt felhasználóhoz tartozik, a privát kulcs jogosultsága 0600, és az ellenőrzött kiszolgálókulcs megfelel az aliasnak. |
| `REMOTE_UNREACHABLE` vagy `COPY_FAILED` | Ellenőrizd a DNS-t, a portot, a tűzfalat, a távoli függőségeket, a jogosultságokat és a szabad helyet. A naplóban keresd a 255-ös SSH-kilépési kódot, az időtúllépést vagy az átvitel és az ellenőrzés kimenetét. A helyi elsődleges archívum elérhető marad. |
| Adatbázis-parancs hibája vagy időtúllépése | Futtasd ugyanazt a parancsot az alkalmazás konténerében. Ellenőrizd a hitelesítő adatokat, a cél jogosultságait, a parancs elérhetőségét, az időkorlátot és azt, hogy az előző export használható-e. |
| A Docker socket nem érhető el | Docker-alapú elő- vagy utóparancsnál ellenőrizd a `docker compose exec backup docker version` kimenetét, az opcionális socket-csatolást és a felhasználó hozzáférését. A csak fájlokat kezelő feladatok a szokásos fájlrendszer-hozzáférést használják. |
| MQTT-hitelesítési vagy kiszolgálóhiba | Iratkozz fel ugyanabból a hálózatból egy tesztfiókkal. Ellenőrizd a kiszolgáló címét, a CA-t, a felhasználónevet, a hitelesítő adatok forrását, a témához tartozó hozzáférési szabályokat és a portot. A sikertelen közzététel a feladat naplójában figyelmeztetésként jelenik meg. |
| Hiányzó vagy elavult Home Assistant-érzékelő | A Fejlesztői eszközökben ellenőrizd az entitásazonosítókat, és figyeld a teljes MQTT-témát. Nézd meg az MQTT-integráció beállítását, a témaelőtagot, a kiszolgáló üzenetmegőrzését és az utolsó sikeres mentés időpontját. |
| `JOB_ALREADY_RUNNING` | Nézd meg az előző futás naplóját, és várd meg a futó vagy várakozó példány befejezését. A zárolások a hozzájuk tartozó folyamatok befejeződésekor oldódnak fel. Amíg bármelyik példány aktív lehet, tartsd meg a zárolási fájlokat. |
| A régi archívumok megmaradnak | Ellenőrizd, hogy az érintett célra készült-e új, ellenőrzött archívum, sikeresek voltak-e az utóparancsok, pozitív-e a megőrzési darabszám, és a fájlnevek megfelelnek-e a feladat formátumának. Nézd meg a törléshez szükséges jogosultságokat és a `RETENTION_FAILED` jelzést. |
| A régi naplók megmaradnak | Ellenőrizd a `logging.retention_days` értékét, a napi takarítás ütemezését, a napló csatolásának írhatóságát és a fájlok módosítási idejét. Az aktív naplók és a más célú fájlok megmaradnak. |

## Biztonság és korlátok

- Korlátozd a célok gyökérkönyvtáraihoz, a naplókönyvtárakhoz, az állapotadatokhoz, a konfigurációhoz és a megbízható elő- és utóparancsok programkódjához tartozó írási jogokat. A mentés kiszűri az útvonalak és csatolások nyilvánvaló ütközéseit. A biztonságos működés feltétele, hogy a rendszergazda a futás teljes ideje alatt felügyelje ezeket a könyvtárakat és csatolásaikat.
- Az alapértelmezett `BACKUP_HOST_ROOT=/` írható bind csatolásként teszi elérhetővé a gazdagép fájlrendszerét. Korlátozd a hozzáférést egy szűkebb gyökérkönyvtárral, vagy csatold külön a csak olvasható forrásokat és az írható célokat. A feladat csak a konfigurációban felsorolt forrásokat járja be.
- Ha nincs szükség a Docker socketre, tartsd a csatolt könyvtárfán kívül. Az alapértelmezett Compose-fájl közvetlenül nem csatolja a socketet, de a teljes gazdagép csatolásával egy azon belül lévő socket elérhetővé válhat.
- Használj dedikált SSH-kulcsokat a mentéshez, külön ellenőrizd a kiszolgáló kulcsait, és a távoli felhasználónak csak a mentési könyvtárhoz és a szükséges parancsokhoz adj hozzáférést. Védd az MQTT-kiszolgáló hitelesítő adatait, az exportokat, az archívumokat és a naplókat. A tar.gz tömörítés nem titkosítja a tárolt adatokat.
- A tükrözés helyben frissíti a célkönyvtárat. A fájlok egyenként cserélődnek, közös időpontot rögzítő pillanatkép nélkül. Ha konzisztenciára van szükség, állítsd meg az alkalmazás írásait, exportálj a támogatott klienssel, vagy adj meg fájlrendszer-pillanatképet forrásként.
- A külső fájlrendszer azonosságát a mentés azon a csatoláson ellenőrzi, amelyet a konténer lát. A jelzőfájl az adott meghajtóra legyen egyedi. Az automatikus takarításhoz az archívumok és naplók neve maradjon a szokásos formátumban.
- Az ütemezett és kézi mentések sikertelen futását a szolgáltatás nem ismétli meg automatikusan, és az elmaradt futásokat nem pótolja. Az MQTT-jelentések az üzemeltetésről adnak visszajelzést. Az adatok és az alkalmazás konzisztenciáját külön visszaállítási próbával ellenőrizd.
- A további célok csökkentik annak kockázatát, hogy egy példány elvesztésével minden mentés elvesszen. Az azonos hitelesítő adatokkal elérhető vagy írhatóan felcsatolt másolatok továbbra is sérülékenyek egy illetéktelen hozzáféréssel vagy zsarolóvírussal szemben. A módosíthatatlan és az offline tároláshoz független védelem kell.

## Futtatás közvetlenül Linuxon

Telepítsd a Bash 5 vagy újabb verzióját, valamint a GNU coreutils, GNU findutils, GNU tar/gzip, util-linux, procps, rsync, OpenSSH-kliens, jq, tzdata, Mike Farah-féle yq v4 és Supercronic eszközöket. MQTT-hez a mosquitto-clients csomagra, Docker-parancsot használó elő- vagy utóparancshoz a Docker parancssori kliensére is szükség van. A rögzített yq- és Supercronic-verziókat, valamint azok SHA-256 lenyomatait a [Dockerfile](Dockerfile) tartalmazza. Közvetlen futtatáskor a parancsot futtató felhasználó jogosultságai és a gazdagép útvonalai érvényesek.

```bash
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/docker-backup"
export HOST_ROOT=''
export BACKUP_CONFIG="$PWD/config.yaml"
export BACKUP_STATE_DIR="$state_root/state"
export BACKUP_RUN_DIR="$state_root/run"
bash scripts/backup.sh --validate
bash scripts/backup.sh --job documents --dry-run
bash scripts/backup.sh --job documents
bash scripts/entrypoint.sh
```

Futtatás előtt a konfiguráció napló- és kimeneti útvonalai olyan könyvtárakra mutassanak, amelyeket a kiválasztott felhasználó írhat. Ha azt szeretnéd, hogy a közvetlenül Linuxon futó ütemező a rendszerrel együtt induljon, állítsd be a választott folyamatfelügyelőben.

## Fejlesztés és tesztelés

```bash
docker build -t docker-backup:local .
docker build --target test -t docker-backup:test .
docker run --rm -v "$PWD:/repo:ro" docker-backup:test bash /repo/tests/check.sh
docker run --rm docker-backup:test
bats --print-output-on-failure tests/docker
```

A tesztkonténerkép tartalmazza a Bats és a ShellCheck eszközöket, valamint a helyi visszacsatolási címen elérhető MQTT- és SSH-szolgáltatásokat. A Docker-tesztcsomag Linux-gazdagépen fut Bats, Docker és Compose használatával. Generált gazdagépi útvonalakkal és ideiglenes, névvel ellátott állapotkötetekkel ellenőrzi a Compose első indítását, a hiányzó bind csatolásokat, a konténer újralétrehozását és egy valódi, percre ütemezett futást. A CI ellenőrzi a YAML-t, futtatja a ShellChecket, az egység- és integrációs teszteket, valamint a helyi konténerkép-építést. A külön kiadási munkafolyamat amd64 és arm64 konténerképeket épít a GHCR-re, amikor egy karbantartó verziócímkét küld fel.

A Bash vezérli az eszközöket, a yq beolvassa a YAML-t, a jq ellenőrzi és JSON-ná alakítja az adatokat. A szolgáltatás az állapotot privát köteten tárolja, a JSON-fájlokat atomi művelettel cseréli. A biztonsági tervezési döntéseket a [DESIGN.md](DESIGN.md), a kiadások előzményeit a [CHANGELOG.md](CHANGELOG.md) tartalmazza.
