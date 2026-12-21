# backupeverything

[English](README.md) · Magyar

A backupeverything Linuxon fut, és rsync-kel tükrözi a fájlokat és könyvtárakat. A `config.yaml`-ban adhatod meg, hogy mit, hova és mikor mentsen. Az adatbázis-exportot, az archiválást és a monitorozást is itt állíthatod be.

## Tartalom

- [Telepítés kész image-ből](#telepítés-kész-image-ből)
- [Interaktív konfigurációszerkesztő](#interaktív-konfigurációszerkesztő)
- [Gyorsindítás](#gyorsindítás)
- [Így működik a mentés](#így-működik-a-mentés)
- [A host fájlrendszere és a mountok](#a-host-fájlrendszere-és-a-mountok)
- [Mentési feladatok és ütemezés](#mentési-feladatok-és-ütemezés)
- [Gyakorlati példák](#gyakorlati-példák)
- [Adatbázis-mentés és konzisztencia](#adatbázis-mentés-és-konzisztencia)
- [SSH-kapcsolatok](#ssh-kapcsolatok)
- [Archívumok, másolatok és megőrzés](#archívumok-másolatok-és-megőrzés)
- [Konfigurációs referencia](#konfigurációs-referencia)
- [Parancssori használat](#parancssori-használat)
- [Logok és konténerállapot](#logok-és-konténerállapot)
- [MQTT-monitorozás](#mqtt-monitorozás)
- [Home Assistant](#home-assistant)
- [Visszaállítás mentésből](#visszaállítás-mentésből)
- [Hibaelhárítás](#hibaelhárítás)
- [Biztonság és korlátok](#biztonság-és-korlátok)
- [Futtatás közvetlenül Linuxon](#futtatás-közvetlenül-linuxon)
- [Fejlesztés és tesztelés](#fejlesztés-és-tesztelés)

## Telepítés kész image-ből

Készíts külön könyvtárat a telepítéshez. Miután kiválasztottad az image-et, a `docker compose run --rm configurator` paranccsal már a szolgáltatás indítása előtt létrehozhatod vagy módosíthatod a konfigurációt. A lépéseket a [szerkesztő útmutatójában](#interaktív-konfigurációszerkesztő) találod.

| Fájl | Mit használj? |
| --- | --- |
| `docker-compose.yaml` | Mentsd el ezen a néven a [docker-compose.image.example.yaml](docker-compose.image.example.yaml) fájlt. |
| `config.yaml` | Készítsd el a szerkesztővel, használd a meglévő fájlodat, vagy indulj ki a [minimális példából](examples/minimal/config.yaml). Ellenőrizd, hogy megvannak-e a források és a beállítások szerint szükséges cél- és logkönyvtárak. |
| `.env` | Indulj ki az [.env.example](.env.example) fájlból. Ha a host fájlrendszerének csak egy részét szeretnéd átadni, állítsd a `BACKUP_HOST_ROOT`-ot egy már létező könyvtárra. |

### Melyik image-et válaszd?

A `.env` fájlban egyetlen `BACKUP_IMAGE` sort adj meg. A kész image-et használó Compose-példa alapértelmezés szerint a `latest-legacy` taggel jelölt image-et tölti le. A repository gyökerében lévő `docker-compose.yaml` és a külön mountokat használó példák helyben építik az image-et. Ezeknél a `BACKUP_BASE_IMAGE` beállítással választhatod ki, melyik disztribúcióra épüljön az image.

| Környezet | Aktuális image | Előző image |
| --- | --- | --- |
| Debian Trixie slim, Linux amd64 és arm64 | `ghcr.io/redakker/backupeverything:latest` | `ghcr.io/redakker/backupeverything:previous` |
| Rocky Linux 8, csak Linux amd64 | `ghcr.io/redakker/backupeverything:latest-legacy` | `ghcr.io/redakker/backupeverything:previous-legacy` |

Ha például újabb Dockert használsz, és a hoston az összes szükséges könyvtár a `/mnt` alatt van, így nézhet ki a `.env` fájlod.

```dotenv
BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest
BACKUP_HOST_ROOT=/mnt
```

A `4.9.0-11-amd64` kernelt és Docker Engine 19.03.15-öt (API 1.40) futtató Debian 9-es gépen a `BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest-legacy` sort használd. Ehhez az image-hez egyetlen Docker Schema 2 manifest tartozik, a rétegeket gzip tömöríti. A CI újabb kernelen és Docker-verzión fut, ezért az éles gépen is próbáld ki az image letöltését, az ütemezést és a Docker socketet használó hookokat.

### Telepítés, frissítés és visszaállás

Az első telepítéskor és minden frissítéskor a telepítési könyvtárból futtasd az alábbi parancsokat. Ha helyben épített image-ről váltasz, tartsd meg a Compose-projekt nevét, hogy a szolgáltatás továbbra is a meglévő `state` volume-ot használja.

```bash
docker compose pull backup && docker compose up -d --no-build backup
docker compose ps backup
docker compose logs --tail=80 backup
```

Az előző image-hez a `.env` fájlban írd át a `latest-legacy` taget `previous-legacy`-ra, illetve a `latest` taget `previous`-ra, majd futtasd újra a fenti parancsokat. Ha ismét a legfrissebb image-et szeretnéd használni, állítsd vissza az eredeti taget, és ismételd meg a frissítést. A shellben exportált `BACKUP_IMAGE` felülírja a `.env` beállítását. Az image cseréjekor a konfiguráció, a mentések és az állapotadatok megmaradnak. A következő közzétételkor már másik image-re mutathat az előzőként megjelölt tag.

A szerkesztő a mentőprogrammal együtt frissül. A következő indításnál a Compose a pull policy szerint választja ki az image-et. Ugyanaz a tag időközben már más digestre mutathat, mint amiből a futó konténer készült. Frissítés után a `docker compose up -d --force-recreate backup` paranccsal hozd létre újra a konténert, hogy a szolgáltatás is a kiválasztott verzióval fusson.

### Hogyan kerülnek fel az image-ek a GHCR-be?

A [CI](.github/workflows/ci.yaml) minden push után elindul a `main` ágon. A közzétételhez mindkét buildnek át kell mennie a Compose-ellenőrzéseken, a unit teszteken, valamint a szolgáltatásokat és a Dockert érintő integrációs teszteken. A modern buildnél a CI a ShellChecket is futtatja, és ellenőrzi a konfigurációt. Pull requestnél csak a build és az ellenőrzések futnak le.

Kézi indításhoz az **Actions → CI → Run workflow** menüben válassz ágat. A workflow csak a `main` ág legfrissebb commitjából készült image-eket teszi közzé. Ha bejelölöd a `cleanup_dry_run` opciót, a közzététel ugyanúgy megtörténik, de a workflow csak kilistázza a törölhető verziókat.

A Buildx először mindkét image-et tag nélkül tölti fel. A CI a digest alapján ellenőrzi őket. Ha például új a modern image, a `previous` tag először megkapja a `latest` eddigi manifestjét, és csak ezután frissül a `latest`. A két legacy tag ugyanígy, a modern image-től függetlenül frissül. Az első közzétételkor még nincs mire visszaállni. A `previous` és a `previous-legacy` csak akkor jön létre, amikor először változik az adott image digestje. Ha a digest változatlan, a korábbi image is megmarad.

A tagek külön lépésekben frissülnek. Ha a folyamat félbeszakad, ellenőrizd a logban a digesteket, majd a hiba javítása után indítsd újra a CI-t a `main` ágon.

Az image-ek ellenőrzése után a [ghcr-cleanup-action](https://github.com/dataaxiom/ghcr-cleanup-action/tree/ac45a8c04b1eb4b27974ca79a0a74f344c93664b) először csak listázza, melyik tag nélküli verziókat törölné a GHCR-ből. A CI minden taghez összegyűjti a hozzá tartozó manifestek digestjét. A kézzel felvett tageket, az egyes architektúrákhoz tartozó manifesteket és a build eredetét igazoló adatokat is figyelembe veszi. Ha a listán védett digest szerepel, a törlés elmarad. Egyébként az action törli a felesleges verziókat, majd a CI újra ellenőrzi az image-eket. A workflow futása közben ne módosítsd kézzel a tageket.

### A GHCR beállítása és hibaelhárítás

- **Első közzététel.** Nyilvános repositoryhoz is tartozhat privát csomag. Az első sikeres feltöltés után a **Packages → backupeverything → Package settings → Danger Zone → Change visibility** menüben válaszd a **Public** lehetőséget. Így bejelentkezés nélkül is letöltheted az image-eket. [A GitHubon ezt a módosítást nem lehet visszavonni.](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-your-personal-account)
- **`manifest unknown`.** Vesd össze a `docker compose config --images` kimenetét a csomag tagjeivel. Nézd meg, hogy a CI már közzétette-e a választott image-et. Első telepítéskor az aktuális taget használd. Helyi build vagy sikeres pull request után még nem kerül új tag a GHCR-be.
- **`unauthorized` vagy `denied` letöltéskor.** Ellenőrizd a csomag láthatóságát. Nyilvános csomagnál a `docker --config "$(mktemp -d)" pull ghcr.io/redakker/backupeverything:latest-legacy` paranccsal a mentett bejelentkezési adatok nélkül próbálhatod ki a letöltést. A parancs végén a saját környezetedhez tartozó taget add meg.
- **A CI nem tud feltölteni vagy törölni.** Ellenőrizd, hogy a csomag össze van-e kapcsolva a `redakker/backupeverything` repositoryval, majd nézd meg a **Package settings → Manage Actions access** beállításait. A feltöltéshez és a törléshez a workflow a beépített `GITHUB_TOKEN`-t használja `packages: write` jogosultsággal. [A verziók törléséhez a repositorynak adminjog kell a csomaghoz.](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-in-a-github-actions-workflow) Ha csak a törlés hibázott, az új image-ek már elérhetők lehetnek.

## Interaktív konfigurációszerkesztő

**Ha Dockert használsz, érdemes itt kezdened.** Mentsd a [kész image-hez tartozó Compose-fájlt](docker-compose.image.example.yaml) `docker-compose.yaml` néven a telepítési könyvtárba, és válaszd ki az image-et a `.env` fájlban a fentiek szerint. Ha van már `config.yaml` fájlod, hagyd mellette. Új telepítésnél a szerkesztővel már az első indítás előtt elkészítheted. A hoston elég a Docker és a Compose. Mindkét image tartalmazza a szerkesztőt és az ellenőrzéshez szükséges eszközöket, így a repository klónozását és a script külön letöltését is kihagyhatod.

```bash
docker compose run --rm configurator
```

A Compose a szolgáltatás nevéből tudja, hogy ehhez a futáshoz engedélyeznie kell a `tools` profilt. A sima `docker compose up -d` kihagyja a szerkesztőt. A szerkesztő eléri a hálózatot az SSH-kapcsolatok beállításához és ellenőrzéséhez. Kilépéskor a konténere megszűnik. Akkor is használhatod, ha a `backup` áll, és akkor is, ha éppen fut.

Ha régebbi Compose-fájlod van, másold át a hozzá illő példából a `configurator` szolgáltatást, és tölts le egy olyan image-et, amelyikben már benne van a szerkesztő. Ha a repositoryból dolgozol, a két szolgáltatás ugyanazokkal a beállításokkal épül. A forráskód frissítése után a `docker compose run --rm --build configurator` paranccsal építheted újra és indíthatod el a szerkesztőt.

### Mentési feladatok létrehozása és módosítása

Az alábbi rövidített példa az első feladat felvételét mutatja. Az útvonalakat a host kiválasztott gyökérkönyvtárán belül add meg.

```text
 BACKUPEVERYTHING  /  Configuration Editor
 Configuration  /config/config.yaml
 Project        backup-everything
 Backend        Docker / legacy
 Backup jobs    0 configured / 0 enabled
 Status         No unsaved changes
 Validation     New draft

 MAIN MENU
   1. General settings
   2. Scheduler settings
   3. Logging settings
   4. MQTT settings
   5. Default job settings
   6. Manage backup jobs
   7. Validate configuration
   8. Preview configuration and changes
   9. Save configuration
  10. SSH Connections
   0. Exit
Select an option > 6
Job number or action > a

 CREATE BACKUP JOB / Step 1 of 5 - Job name
Unique job name > documents
Schedule type > 7
Time (HH:MM) > 03:00
[SUCCESS] Schedule configured in draft. Daily at 03:00 (0 3 * * *)
First source file or directory > /srv/documents
Another source path, e to edit, Enter to finish >
Mirror destination > /mnt/backup/documents
Add job to draft? (y / a advanced / :b back / n cancel) > y
[SUCCESS] Job 'documents' added to the draft.
```

- Soronként egy forrást írj be. Az utolsó után üres sorban nyomj Entert. Választhatsz percenkénti, óránkénti, napi, heti vagy havi ütemezést, megadhatod a lépésközt, és saját ötmezős cron kifejezést is írhatsz. Az óránkénti lépésközt a cron minden nap éjféltől számolja. Az időzónát a **General settings** menüben ellenőrizd.
- Az összesítésnél az `a` gombbal éred el a további beállításokat. Meglévő feladathoz válaszd a **6**-os menüpontot, majd a feladat sorszámát. Itt állíthatod be a forrásokat és a mountok védelmét, a tükörkönyvtár létrehozását (`15`), a kizárásokat, a szinkronizálást és a törlést, az archiválást, a helyi és SSH-s másolatokat, valamint az elő- és utóparancsokat. A hiányzó célkönyvtárakat készítsd elő, vagy ahol lehet, célonként engedélyezd a létrehozásukat a `force` beállítással. A szerkesztő nem hoz létre mentési könyvtárakat.
- A feladatlistában a `c` gombbal készíthetsz másolatot egy feladatról. Az új feladat letiltva indul, de már így is külön tükörkönyvtár kell neki. Nézd át az örökölt archívum- és másolati célokat is, mert az írható útvonalak nem fedhetik egymást. Az `m` gombbal módosíthatod a sorrendet.
- Enterrel megtarthatod az aktuális értéket. A `0` elfogadja a menüben végzett módosításokat és visszalép. A `:b` visszalép, a `:c` elveti az adott menüben vagy a varázslóban végzett módosításokat. A `:u` törli az opcionális beállítást, a `:i` visszaállítja az öröklést. Ha magát a `:c` szöveget szeretnéd beírni, duplázd meg az első kettőspontot (`::c`). Listában sorszámmal szerkeszthetsz egy elemet, az `a` újat vesz fel, az `m` áthelyez, az `r` eltávolít. Ahol lehet üres a lista, az `x` kifejezetten üres listát állít be.
- Az **5**-ös menüpontban a közös alapértékeket módosíthatod. A beágyazott beállításokat mezőnként írhatod felül. Ha egy feladatnál szerkesztesz egy örökölt listát, a teljes lista helyére saját lista kerül. Az `exclude: []` például minden kizárást megszüntet ennél a feladatnál, a `:i` újra érvénybe lépteti az örökölt mintákat. Az alapértékek módosítása után nézd meg, melyik érték honnan származik és mi érvényesül a feladatnál.
- Többsoros parancshoz írj `:m`-et, a végén pedig külön sorba `:end`-et. A `::end` szövegből `:end` lesz. Ha a parancs végén is kell sortörés, hagyj egy üres sort a lezárás előtt. A parancsot a szerkesztő változtatás nélkül tárolja. Később a mentést végző szolgáltatás jogosultságaival fut majd. Az MQTT-hitelesítést külön készítsd elő. Csak a változók nevét vagy a fájlok útvonalát add meg. A szerkesztő nem olvassa ki a hivatkozott titkokat, nem futtat parancsokat a konfigurációból, és nem kapcsolódik a brokerhez. SSH-n csak a kapcsolat beállításakor, tesztelésekor és a távoli cél ellenőrzésekor lép be.
- A főmenü **7**-es pontja a mentőprogram sémája és útvonalszabályai alapján ellenőrzi a szerkesztett konfigurációt, az időzónát is megvizsgálja, az ütemezést pedig a Supercronic ellenőrzi. A **8**-as pontban áttekintheted a változásokat, a tényleges beállításokat és a feladatokat. A nyers YAML-ban a parancsok is látszanak, ezért a megjelenítéshez külön megerősítés kell. A **9**-es pont mentés előtt újra ellenőriz és jóváhagyást kér. A **0**-val kiléphetsz. Ha van még el nem mentett módosításod, mentheted, elvetheted vagy folytathatod a szerkesztést. A YAML-t továbbra is módosíthatod kézzel.

### Mentés és a változások érvényesítése

Alapbeállításokkal a szerkesztőben látható `/config/config.yaml` fájlt a hoston **a Compose-fájl mellett, `config.yaml` néven** találod. A **9**-es menüpontban erősítsd meg a mentést az `y` billentyűvel. Várd meg a `[SUCCESS] Configuration saved to /config/config.yaml` üzenetet. A sikeres ellenőrzés után a módosításaid még csak a memóriában vannak. Ha nem sikerül menteni, kilépés előtt a **8 → 1** menüpontban megnézheted a teljes YAML-t. Vigyázz, a parancsokban érzékeny adatok is lehetnek. Ha elveted a módosításokat vagy megszűnik a konténer, az el nem mentett változások elvesznek.

Olyan írható könyvtárat válassz, amelyhez csak megbízható felhasználók férnek hozzá. A zároláshoz, a privát ideiglenes fájlokhoz, a biztonsági másolathoz és az atomi fájlcseréhez a teljes könyvtárat mountolni kell. Alapbeállításokkal a konténer a konfiguráció mellett lévő fájlokhoz is hozzáfér, köztük a `.env`-hez és a Compose-fájlhoz. A szerkesztő ezeket érintetlenül hagyja. A saját SSH-kulcsaidat tartsd máshol. A mentéshez létrehozott kulcsok a közös `data/ssh` könyvtárba kerülnek. A `backup` továbbra is csak olvasásra kapja meg a konfigurációs fájlt.

**WSL és külön konfigurációs könyvtár.** WSL alatt a `/mnt` alá csatolt Windows-meghajtókon előfordulhat, hogy a fájlrendszer akkor is `0777` jogosultságot jelez, ha csak a tulajdonosnak adtál hozzáférést. A szerkesztő ilyenkor nem írja ki a konfigurációt. A forráskód maradhat a Windows-meghajtón. A repository gyökerében lévő és a kész image-hez tartozó Compose-fájlban is megadhatsz a két szolgáltatásnak egy közös könyvtárat a Linux fájlrendszerén. A könyvtárnak indításkor már léteznie kell. Új telepítésnél futtasd a következő parancsokat a Compose-fájl könyvtárából.

```bash
export BACKUP_CONFIG_DIR="$HOME/.config/backupeverything"
mkdir -p -m 700 "$BACKUP_CONFIG_DIR"
docker compose run --rm configurator
```

Ha helyben módosítottad a forráskódot, az utolsó parancs helyett a `docker compose run --rm --build configurator` paranccsal indítsd a szerkesztőt. A fájlt a hoston a `$BACKUP_CONFIG_DIR/config.yaml` útvonalon találod. A további Compose-parancsoknál is legyen beállítva a változó. A Compose-fájl melletti `.env`-be is beírhatod a `BACKUP_CONFIG_DIR=/home/youruser/.config/backupeverything` sort a saját könyvtárad teljes útvonalával. A beállítás nem helyezi át a fájlokat. Ha már van konfigurációd, váltás előtt másold át biztonságosan. A külön mountokat használó példák továbbra is a saját könyvtárukban keresik a fájlt. Natív futtatáskor add meg a `--config "$BACKUP_CONFIG_DIR/config.yaml"` kapcsolót.

A Compose alapból az image-ben beállított felhasználóval, rootként indítja a szerkesztőt. Az új fájl jogosultsága `0600`, konténerben rootként létrehozva a mountolt könyvtár UID-jét és GID-jét kapja. Meglévő fájlnál a tulajdonos és a jogosultságok a csere után és az időbélyeges másolaton is megmaradnak. Ha ez nem sikerül, ellenőrizd a fájl és a könyvtár jogosultságait. A kulcsok kezeléséhez a mentéssel azonos felhasználót válaszd. Ha csak a YAML-t szerkeszted, a saját Linux-felhasználóddal is indíthatod.

```bash
docker compose run --rm --user "$(id -u):$(id -g)" configurator
```

Módosításkor a korábbi fájl ugyanabba a könyvtárba kerül, például `config.yaml.bak.20261215-232000` néven. Névütközéskor sorszámot is kap. A másolatokat védd az illetéktelen hozzáféréstől, és gondoskodj a takarításukról. Változtatás nélkül a fájl érintetlen marad. A mentéshez rendes fájl, könyvtáron működő `flock`, hard link és atomi átnevezés kell. Kerüld a szimbolikus linkeket, a több néven elérhető konfigurációs fájlokat és azokat a fájlrendszereket, amelyek nem őrzik meg a Unix-jogosultságokat.

A közös könyvtár zárolását a szerkesztő többi példánya figyelembe veszi, más programok viszont figyelmen kívül hagyhatják. Ütközéskor nyisd meg újra a konfigurációt, és egyeztesd a módosításokat. Hibás YAML, nem támogatott tag, horgony vagy alias esetén előbb javítsd kézzel a fájlt, vagy állíts vissza egy ellenőrzött másolatot. A formázás és a megjegyzések helye változhat, különösen átrendezéskor vagy a YAML újragenerálásakor.

A külön futó szerkesztőkonténerből nem látszanak a host adatkönyvtárai. A sikeres ellenőrzésből nem derül ki, hogy rendben vannak-e a mountok, a jogosultságok és a hitelesítés, van-e elég hely, illetve sikerül-e a mentés és a visszaállítás. Ellenőrizd a tényleges környezetet, és különösen törlés engedélyezése előtt nézd át a dry-run kimenetét.

A szerkesztő nem indítja újra a szolgáltatást. Első telepítéskor a konfiguráció mentése és a könyvtárak előkészítése után futtasd a hoston az alábbi parancsot.

```bash
docker compose up -d backup
```

Meglévő telepítésnél **hozd létre újra a konténert**. Az atomi csere után a külön fájlként mountolt konfiguráció még a régi inode-ra mutathat, az ütemező pedig az induláskor készített snapshotot használja. Egy sima újraindítással így kimaradhat a változás. A `run_on_startup` beállítású engedélyezett feladatok azonnal elindulhatnak.

```bash
docker compose up -d --force-recreate backup
docker compose ps backup
docker compose logs --tail=80 backup
```

### Közvetlen Docker-indítás és natív Linux

A konfiguráció könyvtárából futtasd a két parancs egyikét. Az első a modern, a második a legacy image-et használja. A konténerben a `/config` erre a könyvtárra mutat, így a fájl és a korábbi változatok a konténer törlése után is megmaradnak. A Docker és a Compose a pull policy szerint letöltheti a hiányzó image-et. A letöltéshez a Docker daemonnak el kell érnie a registryt.

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest \
  --config /config/config.yaml
```

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest-legacy \
  --config /config/config.yaml
```

Linuxon közvetlenül is elindíthatod az [önálló Bash scriptet](backupeverything-config.sh). Alapból a script tényleges helye mellett keresi a fájlt, akkor is, ha másik könyvtárból indítod.

```bash
./backupeverything-config.sh
bash backupeverything-config.sh
./backupeverything-config.sh --config /srv/backup/config.yaml
NO_COLOR=1 ./backupeverything-config.sh
./backupeverything-config.sh --help
```

Az indításhoz elég a Bash 4.4. A helyi szerkesztéshez kell a mentőprogram megfelelő verziója a script melletti `scripts/lib` könyvtárral, vagy egy kompatibilis `backup` a `PATH`-on. Szükség van még a Mike Farah-féle yq v4-re, legalább 1.6-os jq-ra, a Supercronicra, a tzdata, GNU coreutils és util-linux csomagokra, valamint a cmp parancsra. A mentés összes függőségét a [natív futtatásnál](#futtatás-közvetlenül-linuxon) találod. Közvetlen Linux-útvonalakhoz állítsd be a `HOST_ROOT=''` értéket. A kézi indítás a következő alkalommal már az új fájlt olvassa. A felügyelt ütemezőt indítsd újra, hogy frissüljön a snapshot.

Ha csak a scriptet töltötted le, vagy hiányzik valamelyik eszköz, a teljes szerkesztés futhat a kiválasztott helyi Docker image-ben. A szerkesztő a mentéshez hasonlóan alapból rootként fut a konténerben, és a konfiguráció könyvtára alatti `data` könyvtárat csatolja a `/data` útvonalra. A hiányzó image letöltéséhez az indító megerősítést kér. A `BACKUP_IMAGE` értékét exportáld a shellben, vagy írd be közvetlenül a konfiguráció könyvtárában lévő `.env` fájlba. A shellben megadott értéknek van elsőbbsége. Debian 9-en használd a legacy taget. A kész image-es telepítés alapértéke `latest-legacy`. Összetettebb Compose-helyettesítéseknél exportáld a feloldott értékeket, vagy indítsd a szerkesztőt a Compose-zal. A script nem futtatja a `.env` tartalmát. Ha egyik módon sem tudja ellenőrizni a konfigurációt, mentés nélkül kilép.

A `--no-color` kapcsolóval, a `NO_COLOR` változóval vagy a `TERM=dumb` beállítással kikapcsolhatod a színeket. Átirányított be- vagy kimenetnél a színezés automatikusan kikapcsol. A kilépési kód `0` szabályos kilépéskor és a módosítások elvetésekor, `1` fájlhiba vagy megszakadó bemenet (EOF), `2` hibás paraméterezés, `3` hiányzó futtatási környezet, `130` SIGINT és `143` SIGTERM esetén. Ha a konténer el sem indul, a Docker saját hibakódot adhat.

## Gyorsindítás

### Telepítés

A telepítéshez Docker és Docker Compose kell egy Linux gépen. Klónozd a repositoryt, majd a projekt gyökerében másold a minimális példát `config.yaml` néven.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Konfiguráció

A `config.yaml`-ban állítsd be a forrásokat (`sources`), a célt (`destination`) és az ütemezést (`schedule`). A helyi útvonalakat `/` jellel kezdd. Ezeket a program a host kiválasztott gyökérkönyvtárán belül értelmezi.

```yaml
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/backupeverything/source
    destination: /srv/backupeverything/backups/documents
    # force: true
```

Mire a feladat elindul, a forrásoknak létezniük kell. A célkönyvtárat hozd létre előre, vagy engedélyezd a feladatnál a létrehozását a `force: true` beállítással. Ha a célkönyvtár már megvan, a program azon belül létrehozza a mentéshez szükséges fájlokat és alkönyvtárakat.

Az alapértelmezett Compose-fájl a host teljes `/` könyvtárát írhatóan mountolja. Ha a konténernek csak a host egy részére van szüksége, az `.env` fájlban szűkítsd a mountot.

```dotenv
BACKUP_HOST_ROOT=/mnt
```

A YAML-ban továbbra is `/srv/photos` szerepel, de a konténer a hoston már a `/mnt/srv/photos` könyvtárat látja ezen az útvonalon. Ellenőrizd, hogy a konténer olvashatja a forrást és írhat a célba.

### A szolgáltatás indítása

```bash
docker compose up -d --build
```

A Docker Compose read-only módban mountolja a `config.yaml` fájlt. Egy külön named volume tárolja a mentések állapotát és alapértelmezés szerint a futások logjait. A példában szereplő mentési feladat óránként, egész órakor fut, UTC szerint.

### Docker Engine 19.03

A régi környezethez készült build célplatformja az amd64-es Debian 9, Linux 4.9 kernellel, Docker Engine 19.03.15-tel (API 1.40) és Docker Compose v2.20.3-mal. Add hozzá a következő sort a Compose-fájl melletti `.env`-hez. Akkor is itt add meg, ha a külön mountokat használó példák egyikét telepíted.

```dotenv
BACKUP_BASE_IMAGE=rockylinux/rockylinux:8
```

Használd a Docker klasszikus builderét, és az image újraépítésekor mindig töltsd le a friss csomagokat. A konténert az alapértelmezett seccomp profillal futtasd.

```bash
DOCKER_BUILDKIT=0 docker compose build --pull --no-cache backup
docker compose up -d --no-build
```

Újabb Docker hoston hagyd ki a `BACKUP_BASE_IMAGE` beállítást. Így az alapértelmezett Debian Trixie image épül fel. Az alapimage és a Docker CLI kiválasztásáról a [DESIGN.md](DESIGN.md#docker-builds) ír bővebben.

### Az első mentés ellenőrzése

Megvárhatod az első ütemezett futást, vagy kipróbálhatod a mentést kézzel a projekt gyökérkönyvtárából.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

A dry-run a forrásokat és a célokat ellenőrzi, és közben semmit sem hoz létre. A tényleges futás után keresd a `status=success` állapotot.

### Kipróbálás mintaadatokkal

Ha a saját adataid helyett egy mintafájllal próbálnád ki a mentést, használd a mellékelt minimális YAML-t. Hozd létre hozzá ezt a külön könyvtárfát a projekten belül.

```bash
demo="$PWD/demo-host/srv/backupeverything"
mkdir -p "$demo/source" "$demo/backups/documents"
printf 'Hello from the source\n' > "$demo/source/hello.txt"
realpath demo-host
```

Az `.env` fájlban állítsd a `BACKUP_HOST_ROOT` értékét a parancs által kiírt útvonalra, majd indítsd el a szolgáltatást. Az első mentés után hasonlítsd össze a mintafájlt a tükörben lévő másolatával.

```bash
sudo cmp "$demo/source/hello.txt" \
  "$demo/backups/documents/srv/backupeverything/source/hello.txt"
```

### További beállítások

A [gyakorlati példák](#gyakorlati-példák) között találsz többfeladatos konfigurációt, archiválást, külső meghajtóra és távoli gépre készülő másolatokat, adatbázis-mentést és monitorozást. A példákban csak a szükséges könyvtárakat mountolja a Compose, a forrásokat read-only módban. Alapbeállításnál a program legalább 1024 MiB szabad helyet vár a mentés fájlrendszerén.

<details>
<summary>A teljes Compose-fájl</summary>

```yaml
services:
  backup:
    build: &runtime
      context: .
      target: runtime
      args:
        BACKUP_BASE_IMAGE: ${BACKUP_BASE_IMAGE:-debian:trixie-slim}
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      HOST_ROOT: /host
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_HOST_ROOT:-/}"
        target: /host
        bind:
          create_host_path: false
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}/config.yaml"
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

  configurator:
    build: *runtime
    profiles: [tools]
    entrypoint: ["/usr/local/bin/backup-config"]
    command: ["--config", "/config/config.yaml"]
    environment:
      TERM: ${TERM:-xterm}
      NO_COLOR:
      BACKUP_HOST_ROOT: "${BACKUP_HOST_ROOT:-/}"
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}"
        target: /config
        bind:
          create_host_path: false
    read_only: true
    tmpfs: [/tmp]
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER]
    healthcheck:
      disable: true
    logging: {driver: "none"}
    stdin_open: true
    tty: true
    restart: "no"

volumes:
  state:
```

</details>

## Így működik a mentés

1. Induláskor a szolgáltatás ellenőrzi a konfigurációt, és privát snapshotot készít róla. Létrehozza és ellenőrzi a crontabot, lefuttatja az indulásra beállított feladatokat, majd elindítja a Supercronicot az előtérben.
2. A program először megszerzi az adott feladat lockját, majd alapértelmezés szerint a globális lockra vár. Megnyitja a futás logját, rögzíti a `running` állapotot, ellenőrzi az elsődleges célt, és lefuttatja a beállított előparancsokat.
3. Szinkronizálás előtt újra ellenőrzi a célt, és végignézi az összes forrást. Minden forrás a saját alkönyvtárába vagy fájljába kerül a tükörben. Alapértelmezés szerint a forrásból már eltűnt fájlok a tükörben maradnak.
4. Ha archívumra van szükség, a program a feladathoz tartozó tükrözött fájlokat és könyvtárakat tömöríti, majd ellenőrzi az archívumot. Ezután egymástól függetlenül elkészíti a beállított másolatokat. SSH-n közvetlenül rsync-kel is átmásolhatod az adatokat.
5. Az utóparancsok akkor indulnak, ha az elsődleges szinkronizálás és az esetleges elsődleges archiválás sikerült. Ha az utóparancsok sikeresek, a program minden olyan célon érvényesíti a megőrzési szabályt, amelyre ellenőrzött archívum került. Végül rögzíti a futás állapotát. Részleges vagy sikertelen futásnál az utolsó siker időpontja nem változik.

Az rsync a normál fájlok mérete és módosítási ideje alapján dönti el, hogy melyiket kell újramásolni. Másoláskor megőrzi a jogosultságokat és a módosítási időt, a tulajdonosokat pedig numerikus azonosítóval kezeli. A forráskönyvtárban talált szimbolikus linket linkként másolja át. Az eszközfájlokat, a socketeket és a többi speciális fájlt kihagyja. A tulajdonos megtartása a futtató felhasználó jogosultságaitól és a cél fájlrendszerétől függ.

A hard linkek, az ACL-ek és a kiterjesztett attribútumok megőrzését külön kapcsolhatod be. Az rsync egy-egy könyvtár átvitelén belül tudja megtartani a hard linkeket. Sem a megadott forrásútvonal, sem a tükör gyökérkönyvtárának útvonala nem tartalmazhat szimbolikus linket. Ez akkor is érvényes, ha a forrás egyetlen fájl.

### Könyvtárszerkezet és kizárások

Alapértelmezés szerint a tükörben megmaradnak a szülőkönyvtárak is. Ha a `/srv/photos` és a `/home/alex/notes` forrást a `/srv/backup/mixed` alá mented, ezt kapod.

```text
/srv/backup/mixed/
├── home/alex/notes/
└── srv/photos/
```

A `preserve_path: false` beállítással mindkét könyvtár közvetlenül a tükör gyökerébe kerül.

```text
/srv/backup/mixed/
├── notes/
└── photos/
```

Mindkét elrendezés megtartja a forráskönyvtár nevét, akkor is, ha a megadott útvonal végén perjel van. Ha egyetlen fájlt adsz meg forrásnak, a program közvetlenül a hozzá tartozó célfájlba másolja. Rövidített elrendezésnél egy feladaton belül két forrás neve nem egyezhet. Ha megváltoztatod az elrendezést vagy a források listáját, az ellenőrzésig hagyd meg a tükör régi tartalmát. Ha kiveszel egy forrást a listából, az addig mentett tartalma a tükörben marad.

Az `exclude` alá rsync-mintákat írhatsz, amelyek minden könyvtárként megadott forráson belül külön érvényesek. A `".git/"` bárhol illeszkedik, a `"/cache/***"` a forrás gyökerében lévő teljes `cache` alkönyvtárat jelöli, a `"*.tmp"` pedig az ideiglenes fájlnevekre illeszkedik. A fájlként külön felsorolt forrás minden esetben bekerül a mentésbe. Alapértelmezés szerint a program a tükörben már ott lévő kizárt fájlokat sem törli. Az archívum a tükör kijelölt útvonalaiból készül, ezért az ezeken az útvonalakon maradt régi vagy kizárt fájlok is bekerülhetnek.

A `sync.delete: false` megtartja a tükörben azokat a fájlokat, amelyeket a forrásból időközben töröltél. A `sync.delete: true` ezeket a tükörben is törli, az adott forráshoz tartozó alkönyvtárra korlátozva a műveletet. Mielőtt egy meglévő tükrön bekapcsolod a törlést, dry-runban nézd meg a `*deleting` sorokat.

Ha egy kötelező forrás hiányzik, a feladat még a szinkronizálás előtt leáll. Az átvitel csak az rsync 0-s kilépési kódjával számít sikeresnek. A 23-as kód részleges átvitelt jelent, a 24-es pedig azt, hogy egy forrásfájl futás közben eltűnt. Működő rendszeren ez előfordulhat, mert a fájlrendszer mentés közben is változhat. Ha később hiba történik, a már végrehajtott fájlfrissítések és törlések megmaradhatnak.

## A host fájlrendszere és a mountok

A Compose a `BACKUP_HOST_ROOT` változóval kiválasztott hostkönyvtárat a konténer `/host` útvonalára mountolja. A YAML helyi útvonalai `/` jellel kezdődnek, de a konténer ezen a mounton belül keresi őket. Ehhez a program a `HOST_ROOT=/host` alapján hozzáteszi a `/host` előtagot. Az alapbeállításnál a YAML-ban ugyanazokat az abszolút útvonalakat használhatod, mint a hoston. Közvetlen Linux-futtatáskor a `HOST_ROOT=''` beállítással a YAML útvonalai közvetlenül a host `/` könyvtárából értendők.

| Útvonal a `config.yaml`-ban | Útvonal a hoston alapbeállításnál | Útvonal a hoston `BACKUP_HOST_ROOT=/mnt` mellett |
| --- | --- | --- |
| `/srv/photos` | `/srv/photos` | `/mnt/srv/photos` |
| `/backup/photos` | `/backup/photos` | `/mnt/backup/photos` |

Ugyanez érvényes a beállított logkönyvtárakra, a helyi másolatokra, az archívumok könyvtáraira, a mountok ellenőrzésére és a hitelesítő adatokat tartalmazó fájlokra. Az SSH-célok útvonala a távoli gépen értendő.

A mount gyökérkönyvtárának már léteznie kell. A konténer a mounton belül mindenhová írhat, ahová van jogosultsága. Ezt szűkítheted egy kisebb gyökérkönyvtárral, vagy külön bind mountokkal a read-only forrásokhoz és az írható célokhoz. Az utóbbira a projekt példái között találsz mintát. A konténeroldali célútvonalat a `/host` előtagból és a YAML-ban használt útvonalból állítsd össze, és add meg a `bind.create_host_path: false` beállítást. Indítás előtt készítsd elő a mountok gyökérkönyvtárait. A `force: true` beállítású feladat egy már létező, írható bind mounton belül létrehozhatja a saját célkönyvtárát. [Docker bind mountok](https://docs.docker.com/engine/storage/bind-mounts/)

Ha a mount gyökere megváltozik, vagy lecseréled a konfigurációs fájlt, hozd létre újra a konténert a `docker compose up -d --force-recreate backup` paranccsal. Ha a már mountolt YAML-fájlba közvetlenül írsz, elég újraindítani a szolgáltatást a módosítások betöltéséhez.

### Külső meghajtók és hálózati megosztások

Ha egy meghajtó vagy megosztás nincs felcsatolva, a Docker bind mountja az alatta lévő, rendszerlemezen található könyvtárra mutathat. Tartsd meg a `bind.create_host_path: false` beállítást minden ilyen mountnál, és minden olyan bind mountnál, ahol számít, melyik fájlrendszert látja a konténer. A hoston ellenőrizd, hogy a megfelelő fájlrendszer van-e felcsatolva, majd hozz létre rajta egy egyedi jelzőfájlt, például a `/mnt/backup-ssd/.backupeverything-drive` fájlt.

Add meg a `required_mount` és a `sentinel` mezőt minden olyan forrásnál, tükörnél, archívumnál vagy helyi másolatnál, amely ezt a fájlrendszert használja. Dockerben a konténernek pontosan azt a csatolási pontot kell látnia, és ugyanazon a mounton a jelzőfájlnak is egyeznie kell. Linuxon közvetlen futtatáskor a pontos csatolási pont jelzőfájl nélkül is ellenőrizhető. A `sentinel` önmagában is használható. Ilyenkor a jelzőfájl ugyanazon a mounton legyen, mint az adat. [Példa külső meghajtóra](examples/external-drive/README.md)

A Docker alapbeállításánál a bind mountok nem veszik át a host későbbi mountműveleteit. Ha a hoston a konténer indítása után csatolsz fel vagy újra egy fájlrendszert, a konténer még a régi mountot vagy az alatta lévő könyvtárat láthatja. A `findmnt --mountpoint /mnt/backup-ssd` paranccsal a hoston ellenőrizd a mountot, majd hozd létre újra a konténert. A jelzőfájl azt azonosítja, amit a konténer lát. A hoston eközben változhatott a csatolt fájlrendszer.

A program az átviteli könyvtárfán belül elutasítja a beágyazott mountokat. Azt is kiszűri, ha külön bind mounton át megadott útvonalak valójában átfednek ugyanazon a fájlrendszeren. Ha valamelyik forrásban beágyazott mount van, adj meg szűkebb forráskönyvtárakat.

## Mentési feladatok és ütemezés

Minden feladathoz egy szabványos, ötmezős cron kifejezést adj meg. A sorrend perc, óra, a hónap napja, hónap és a hét napja. Ha eltérő időpontokban szeretnél menteni, hozz létre külön feladatokat saját célkönyvtárral.

| Cron kifejezés | Mikor fut? |
| --- | --- |
| `*/5 * * * *` | Ötpercenként |
| `*/30 * * * *` | Egész órakor és félkor |
| `0 * * * *` | Óránként, egész órakor |
| `0 */2 * * *` | Kétóránként, egész órakor |
| `0 3 * * *` | Naponta 03:00-kor |
| `0 4 * * 0` | Vasárnap 04:00-kor |
| `0 3 1 * *` | Minden hónap első napján 03:00-kor |

Az ütemezés módosításához írd át a feladat `schedule` mezőjét, ellenőrizd a konfigurációt, majd indítsd újra a szolgáltatást vagy hozd létre újra a konténert. A letiltott feladatok kimaradnak a crontabból, az induláskori mentésből és a `--all` futtatásból. Az engedélyezett feladat a `run_on_startup: true` beállítással minden újraindításkor egyszer lefut, még a Supercronic indulása előtt. A szolgáltatás nem pótolja az elmaradt futásokat.

A Supercronic, a logok, az állapotadatok és az MQTT-időbélyegek ugyanazt az időzónát használják. Óraátállításkor egy helyi időpont kimaradhat vagy kétszer fordulhat elő. Használj UTC-t, ha ezt el akarod kerülni.

A program először a mentési feladat saját lockját szerzi meg, majd alapértelmezés szerint a globális lockra vár. Ha ugyanaz a feladat már fut vagy futásra vár, a második indítást kihagyja. Alapbeállításnál a különböző feladatok is megvárják egymást. A `scheduler.parallel_jobs: true` a külön indított, független feladatoknak enged párhuzamos futást. A `--all` és az induláskori futtatás a konfigurációban megadott sorrendben, egyesével indítja a feladatokat.

A lockfájlok a mentés privát, tartós állapotkönyvtárában vannak. A lock akkor szabadul fel, amikor az utolsó olyan folyamat is kilép, amely még nyitva tartotta a hozzá tartozó fájlleírót. A program egy példányt támogat ugyanazokkal a célokkal és állapotadatokkal. Ha több példányt telepítesz, mindegyiknek adj saját könyvtárakat, külön volume-ot az állapot tárolására és külön MQTT-topicokat.

Leállításkor a Supercronic bevárja az aktív feladatokat. A `stop_grace_period` értékét a mentések futási idejéhez igazítsd. Ha egy feladat közvetlenül SIGTERM vagy SIGINT jelzést kap, leállítja a felügyelt műveletet, és lehetőség szerint rögzíti a megszakítást. A konténer kényszerített leállítása hiányos tükröt vagy részlegesen megírt fájlt hagyhat hátra. Újraindításkor a szolgáltatás a korábbi `running` bejegyzést `failed` állapotra állítja `JOB_INTERRUPTED` hibakóddal, ha a feladat lockja már szabad.

## Gyakorlati példák

Minden példához tartozik egy teljes Compose-fájl, mentési konfiguráció, minta a környezeti változókhoz és használati útmutató. Használhatod a megadott útvonalakat, vagy mindkét YAML-fájlt átállíthatod a saját adataidra. Indítás előtt hozd létre a mountokhoz szükséges könyvtárakat, és készítsd elő a példában felsorolt külső erőforrásokat.

| Példa | Mit mutat be? |
| --- | --- |
| [Egy könyvtár mentése](examples/minimal/README.md) | Óránkénti helyi mentés kézi ellenőrzéssel |
| [Több forrás](examples/multiple-sources/README.md) | Két forráskönyvtár mentése teljes és rövidített útvonallal |
| [Külön ütemezett mentések](examples/multiple-jobs/README.md) | Dokumentumok 30 percenként, alkalmazás kétóránként, rendszerbeállítások hetente |
| [Kizárások és törlés](examples/exclusions/README.md) | A forrás gyökerére írt minták és a tervezett törlések listázása dry-runban |
| [Tömörített archívumok](examples/archives/README.md) | Napi tar.gz-archívum, az öt legutóbbi példány megtartásával |
| [Külső meghajtó](examples/external-drive/README.md) | A csatolási pont és a jelzőfájl ellenőrzése, célonként külön megőrzési szabállyal |
| [Mentés távoli gépre SSH-n](examples/remote-backup/README.md) | SSH-kulcs beállítása, ideiglenes tar.gz fájl feltöltése, távoli archívumok megőrzése és közvetlen másolás rsync-kel |
| [Adatbázisok](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL és SQLite exportálása |
| [MQTT](examples/mqtt/README.md) | Opcionális hitelesítés az MQTT brokernél, állapotjelentések |
| [Home Assistant](examples/home-assistant/README.md) | Szenzorok, hibaértesítések és jelzés, ha elmarad a mentés |
| [Homelab](examples/homelab/README.md) | Több ütemezés, elő- és utóparancsok, tükrök, archívumok, meghajtóra és SSH-n készülő másolatok, TLS-es MQTT |

## Adatbázis-mentés és konzisztencia

Az elő- és utóparancsokat a program sorban futtatja a `bash -c` segítségével, a mentési folyamat környezetében. A `docker exec` paranccsal például az alkalmazáskonténerben már telepített adatbázisklienst is használhatod. Az exportot először ideiglenes fájlba írd a végleges dump könyvtárán belül. A fájlt csak akkor nevezd át a végleges névre, ha az export sikerült. A könyvtárat az exportáló konténerbe írhatóan, a mentést végző konténerbe read-only módban mountold. Így a mentés újra ellenőrizheti, majd átmásolhatja a kész dumpot. Ha az adat egy másik konténer belső útvonalán vagy egy Docker által kezelt volume-on van, külön tedd elérhetővé a mentést futtató konténernek.

A kapcsolódási adatokat tartsd privát klienskonfigurációban, `.pgpass` fájlban vagy titoktárolóban, illetve használd a már beállított helyi hitelesítést. Az exportálás módját úgy válaszd meg, hogy az adatok konzisztensen kerüljenek a mentésbe.

- A MariaDB/MySQL `--single-transaction` kapcsolója tranzakciós táblákhoz használható, ha export közben nem módosul a séma. Hangold össze a nem tranzakciós táblák írását az exporttal.
- A `pg_dump` egy PostgreSQL-adatbázist exportál. Ha a szerepkörökre és a táblaterekre is szükséged van, mentsd őket külön a `pg_dumpall --globals-only` paranccsal.
- Az SQLite parancssori kliensével a megnyitott kapcsolaton keresztül készíthetsz dumpot vagy adatbázismentést. Ha egy aktív adatbázis fájljait közvetlenül másolod, az adatok és a tranzakciós naplók különböző időpontokból származhatnak.

Ha egy előparancs hibát ad, alapértelmezés szerint leáll a feladat. A `continue_on_error: true` beállítással a program rögzíti a hibát, lefuttatja a következő parancsokat, és a mentés legfeljebb részleges eredményt kaphat. Egy hibás utóparancs sikertelenné teszi a futást, és az archívumok takarítása kimarad. Az utóparancsnál megadott `continue_on_error` csak azt teszi lehetővé, hogy a sorban utána következő utóparancsok lefussanak.

Az időkorlát alapból parancsonként 300 másodperc. A szabványos bemenet üres, de átirányítással vagy heredocból adhatsz neki bemenetet. Megszakításkor a program jelzést küld a helyi parancsfolyamatoknak. A Dockeren vagy más távoli szolgáltatáson át indított parancs a helyi kliens kilépése után is futhat. Az exportot úgy készítsd el, hogy biztonságosan meg lehessen ismételni.

A program a parancs szövegét kihagyja a logból, dry-runban pedig kitakarja. A parancs kimenete közvetlenül a futás és a konténer logjába kerül. Kerüld a hitelesítő adatok kiírását és a shell tracing bekapcsolását.

## SSH-kapcsolatok

A konténerben futó SSH-kliensnek saját home könyvtára van. Attól, hogy a hostról jelszó nélkül be tudsz lépni, a konténer még nem fér hozzá a privát kulcsodhoz és a már ellenőrzött hostkulcsokhoz. A szerkesztő és a mentést végző szolgáltatás ugyanazt a `./data:/data` mountot használja. Elég [a szükséges könyvtárakat csatolnod](examples/remote-backup/docker-compose.yaml), a host gyökérkönyvtárára és a saját `~/.ssh` könyvtáradra nincs szükség.

### Az első távoli mentés beállítása

A példában a mentés helyben **rootként** fut, a `backup.example.com` gépre viszont a **backupuser** felhasználóval lép be. A távoli gépen ehhez nem kell rootjog. Hozd létre előre a `/home/backupuser/backup` könyvtárat. A `backupuser` tudjon írni bele, és érje el a Basht, az rsync-et és a GNU coreutils parancsait.

1. Ha a [kész image-hez tartozó Compose-fájlt](docker-compose.image.example.yaml) használod, nyiss egy terminált a telepítési könyvtárban, és futtasd a `docker compose run --rm configurator` parancsot. A repositoryt nem kell klónoznod. A szerkesztőt [közvetlenül az image-ből](#közvetlen-docker-indítás-és-natív-linux) is indíthatod a `docker run -it` paranccsal. Régebbi telepítésnél frissítsd az image-et és a szerkesztő mountjait, és engedélyezd a hálózatot. Natív Linuxon a mentést végző felhasználóként, a mentéshez beállított `BACKUP_STATE_DIR` értékkel futtasd a `HOST_ROOT='' ./backupeverything-config.sh --config /srv/backup/config.yaml` parancsot. Legyen telepítve az `ssh`, az `ssh-keygen`, az `ssh-keyscan` és az `ssh-copy-id`.
2. Válaszd a **10 SSH Connections → 2 Add SSH connection** menüpontot. Add meg a kapcsolat nevét (`offsite`), a gép címét (`backup.example.com`), a portot (Enterrel 22) és a távoli felhasználó nevét (`backupuser`). A szerkesztő külön ED25519-kulcspárt hoz létre. A privát kulcsot nem védi jelmondat, így az ütemezett mentés felügyelet nélkül is lefuthat.
3. **Ellenőrizd a hostkulcs SHA256-ujjlenyomatát független forrásból.** Kérd el a rendszergazdától megbízható csatornán, vagy nézd meg a szerver konzolján. ED25519 esetén futtasd az `ssh-keygen -E sha256 -lf /etc/ssh/ssh_host_ed25519_key.pub` parancsot. Ha a szerkesztő más algoritmust jelez, az ahhoz tartozó nyilvános hostkulcsot ellenőrizd. A hálózaton lekért kulcs önmagában nem igazolja a szerver kilétét. Csak akkor fogadd el, ha az ujjlenyomat pontosan egyezik.
4. Olvasd el a jelszókezelésről szóló tájékoztatót, majd erősítsd meg a telepítést. Az `ssh-copy-id` felveszi a nyilvános kulcsot a `backupuser` engedélyezett kulcsai közé. Ehhez egyszer szükség lehet a távoli felhasználó jelszavára. Ezt közvetlenül az SSH-kliens kéri be a terminálon. A BackupEverything nem olvassa be és nem naplózza a jelszót, és sem a script, sem a konténer nem tárolja. Ha a szerver nem enged jelszavas belépést, kérd meg a rendszergazdát, hogy engedélyezze a `data/ssh/offsite/id_ed25519.pub` fájlban lévő kulcsot. Utána próbáld újra ugyanazzal a kapcsolattal.
5. A kapcsolat csak sikeres jelszó nélküli belépés után kerül a szerkesztett konfigurációba. Lépj vissza a **0**-val, majd a **6 Manage backup jobs** menüben hozz létre vagy válassz ki egy feladatot. A **11 Local and SSH copies → a → 2** után nevezd el a másolatot, válaszd ki az `offsite` kapcsolatot, és add meg a `/home/backupuser/backup` útvonalat. Itt is létrehozhatsz új kapcsolatot. Meglévő SSH-s másolatnál a **8 Select SSH connection** pontban válthatsz másikra. Visszalépéskor a szerkesztő ellenőrzi, hogy a távoli felhasználó be tud-e lépni a könyvtárba, és tud-e írni bele. Hiányzó könyvtárat nem hoz létre.
6. A főmenüben válaszd a **9 Save configuration** pontot, és erősítsd meg a mentést. Ha a szolgáltatás már fut, a `docker compose up -d --force-recreate backup` paranccsal érvényesítsd a változásokat. A natív ütemezőt a szolgáltatáskezelővel indítsd újra.

A mentett konfiguráció például így nézhet ki. Ebben a példában a helyi forrásnak és a tükörkönyvtárnak már léteznie kell.

```yaml
ssh_connections:
  offsite:
    host: backup.example.com
    port: 22
    username: backupuser

jobs:
  - name: documents
    schedule: "0 3 * * *"
    sources: [/srv/documents]
    destination: /mnt/backup/documents
    # A másoláshoz kulcsos SSH-hitelesítés kell. Előbb válaszd az SSH Connections > Add SSH connection menüpontot.
    # A szerkesztő telepíti és ellenőrzi a kulcsot. A kulcsokat a data/ssh alatt tárolja, a jelszót nem menti.
    copies:
      - name: nightly
        connection: offsite
        destination: /home/backupuser/backup
        retention_count: 14
```

A `connection: offsite` sort több feladatban is használhatod. Mindegyiknek külön távoli célkönyvtárat adj, és ügyelj arra, hogy az egyik se legyen a másik alatt. A korábbi `backup@vault:/srv/archives/photos` formánál hagyd ki a `connection` mezőt. Az ilyen másolatok továbbra is a futtatási környezet OpenSSH-beállításait, aliasait és kulcsait használják. Ha ezekhez külön csatoltad a kulcsokat, hagyd meg a mountot. A kapcsolat kiválasztásakor a teljes régi címet is beírhatod. A névvel felvett kapcsolatoknál a program figyelmen kívül hagyja a többi SSH-beállítást és az SSH-agentet. Kulcsot csak helyben, az interaktív szerkesztőből telepíthetsz. MQTT-n állapotjelentések és monitorozási adatok mennek ki, beállításokat és kulcsokat nem módosíthatsz rajta keresztül.

### A kulcsok védelme, a kapcsolat ellenőrzése és törlése

- **Tárolás.** Dockerben az `offsite` fájljai a Compose-fájl melletti `./data/ssh/offsite/` könyvtárban vannak akkor is, ha külön `BACKUP_CONFIG_DIR`-t adtál meg. Natív Linuxon a helyük `$BACKUP_STATE_DIR/data/ssh/offsite/`. Az útvonalban lehet szóköz. Az idézőjeleket, az aposztrófot, a fordított perjelet, a backticket, a `# backupeverything

[English](README.md) · Magyar

A backupeverything Linuxon fut, és rsync-kel tükrözi a fájlokat és könyvtárakat. A `config.yaml`-ban adhatod meg, hogy mit, hova és mikor mentsen. Az adatbázis-exportot, az archiválást és a monitorozást is itt állíthatod be.

## Tartalom

- [Telepítés kész image-ből](#telepítés-kész-image-ből)
- [Interaktív konfigurációszerkesztő](#interaktív-konfigurációszerkesztő)
- [Gyorsindítás](#gyorsindítás)
- [Így működik a mentés](#így-működik-a-mentés)
- [A host fájlrendszere és a mountok](#a-host-fájlrendszere-és-a-mountok)
- [Mentési feladatok és ütemezés](#mentési-feladatok-és-ütemezés)
- [Gyakorlati példák](#gyakorlati-példák)
- [Adatbázis-mentés és konzisztencia](#adatbázis-mentés-és-konzisztencia)
- [SSH-kapcsolatok](#ssh-kapcsolatok)
- [Archívumok, másolatok és megőrzés](#archívumok-másolatok-és-megőrzés)
- [Konfigurációs referencia](#konfigurációs-referencia)
- [Parancssori használat](#parancssori-használat)
- [Logok és konténerállapot](#logok-és-konténerállapot)
- [MQTT-monitorozás](#mqtt-monitorozás)
- [Home Assistant](#home-assistant)
- [Visszaállítás mentésből](#visszaállítás-mentésből)
- [Hibaelhárítás](#hibaelhárítás)
- [Biztonság és korlátok](#biztonság-és-korlátok)
- [Futtatás közvetlenül Linuxon](#futtatás-közvetlenül-linuxon)
- [Fejlesztés és tesztelés](#fejlesztés-és-tesztelés)

## Telepítés kész image-ből

Készíts külön könyvtárat a telepítéshez. Miután kiválasztottad az image-et, a `docker compose run --rm configurator` paranccsal már a szolgáltatás indítása előtt létrehozhatod vagy módosíthatod a konfigurációt. A lépéseket a [szerkesztő útmutatójában](#interaktív-konfigurációszerkesztő) találod.

| Fájl | Mit használj? |
| --- | --- |
| `docker-compose.yaml` | Mentsd el ezen a néven a [docker-compose.image.example.yaml](docker-compose.image.example.yaml) fájlt. |
| `config.yaml` | Készítsd el a szerkesztővel, használd a meglévő fájlodat, vagy indulj ki a [minimális példából](examples/minimal/config.yaml). Ellenőrizd, hogy megvannak-e a források és a beállítások szerint szükséges cél- és logkönyvtárak. |
| `.env` | Indulj ki az [.env.example](.env.example) fájlból. Ha a host fájlrendszerének csak egy részét szeretnéd átadni, állítsd a `BACKUP_HOST_ROOT`-ot egy már létező könyvtárra. |

### Melyik image-et válaszd?

A `.env` fájlban egyetlen `BACKUP_IMAGE` sort adj meg. A kész image-et használó Compose-példa alapértelmezés szerint a `latest-legacy` taggel jelölt image-et tölti le. A repository gyökerében lévő `docker-compose.yaml` és a külön mountokat használó példák helyben építik az image-et. Ezeknél a `BACKUP_BASE_IMAGE` beállítással választhatod ki, melyik disztribúcióra épüljön az image.

| Környezet | Aktuális image | Előző image |
| --- | --- | --- |
| Debian Trixie slim, Linux amd64 és arm64 | `ghcr.io/redakker/backupeverything:latest` | `ghcr.io/redakker/backupeverything:previous` |
| Rocky Linux 8, csak Linux amd64 | `ghcr.io/redakker/backupeverything:latest-legacy` | `ghcr.io/redakker/backupeverything:previous-legacy` |

Ha például újabb Dockert használsz, és a hoston az összes szükséges könyvtár a `/mnt` alatt van, így nézhet ki a `.env` fájlod.

```dotenv
BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest
BACKUP_HOST_ROOT=/mnt
```

A `4.9.0-11-amd64` kernelt és Docker Engine 19.03.15-öt (API 1.40) futtató Debian 9-es gépen a `BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest-legacy` sort használd. Ehhez az image-hez egyetlen Docker Schema 2 manifest tartozik, a rétegeket gzip tömöríti. A CI újabb kernelen és Docker-verzión fut, ezért az éles gépen is próbáld ki az image letöltését, az ütemezést és a Docker socketet használó hookokat.

### Telepítés, frissítés és visszaállás

Az első telepítéskor és minden frissítéskor a telepítési könyvtárból futtasd az alábbi parancsokat. Ha helyben épített image-ről váltasz, tartsd meg a Compose-projekt nevét, hogy a szolgáltatás továbbra is a meglévő `state` volume-ot használja.

```bash
docker compose pull backup && docker compose up -d --no-build backup
docker compose ps backup
docker compose logs --tail=80 backup
```

Az előző image-hez a `.env` fájlban írd át a `latest-legacy` taget `previous-legacy`-ra, illetve a `latest` taget `previous`-ra, majd futtasd újra a fenti parancsokat. Ha ismét a legfrissebb image-et szeretnéd használni, állítsd vissza az eredeti taget, és ismételd meg a frissítést. A shellben exportált `BACKUP_IMAGE` felülírja a `.env` beállítását. Az image cseréjekor a konfiguráció, a mentések és az állapotadatok megmaradnak. A következő közzétételkor már másik image-re mutathat az előzőként megjelölt tag.

A szerkesztő a mentőprogrammal együtt frissül. A következő indításnál a Compose a pull policy szerint választja ki az image-et. Ugyanaz a tag időközben már más digestre mutathat, mint amiből a futó konténer készült. Frissítés után a `docker compose up -d --force-recreate backup` paranccsal hozd létre újra a konténert, hogy a szolgáltatás is a kiválasztott verzióval fusson.

### Hogyan kerülnek fel az image-ek a GHCR-be?

A [CI](.github/workflows/ci.yaml) minden push után elindul a `main` ágon. A közzétételhez mindkét buildnek át kell mennie a Compose-ellenőrzéseken, a unit teszteken, valamint a szolgáltatásokat és a Dockert érintő integrációs teszteken. A modern buildnél a CI a ShellChecket is futtatja, és ellenőrzi a konfigurációt. Pull requestnél csak a build és az ellenőrzések futnak le.

Kézi indításhoz az **Actions → CI → Run workflow** menüben válassz ágat. A workflow csak a `main` ág legfrissebb commitjából készült image-eket teszi közzé. Ha bejelölöd a `cleanup_dry_run` opciót, a közzététel ugyanúgy megtörténik, de a workflow csak kilistázza a törölhető verziókat.

A Buildx először mindkét image-et tag nélkül tölti fel. A CI a digest alapján ellenőrzi őket. Ha például új a modern image, a `previous` tag először megkapja a `latest` eddigi manifestjét, és csak ezután frissül a `latest`. A két legacy tag ugyanígy, a modern image-től függetlenül frissül. Az első közzétételkor még nincs mire visszaállni. A `previous` és a `previous-legacy` csak akkor jön létre, amikor először változik az adott image digestje. Ha a digest változatlan, a korábbi image is megmarad.

A tagek külön lépésekben frissülnek. Ha a folyamat félbeszakad, ellenőrizd a logban a digesteket, majd a hiba javítása után indítsd újra a CI-t a `main` ágon.

Az image-ek ellenőrzése után a [ghcr-cleanup-action](https://github.com/dataaxiom/ghcr-cleanup-action/tree/ac45a8c04b1eb4b27974ca79a0a74f344c93664b) először csak listázza, melyik tag nélküli verziókat törölné a GHCR-ből. A CI minden taghez összegyűjti a hozzá tartozó manifestek digestjét. A kézzel felvett tageket, az egyes architektúrákhoz tartozó manifesteket és a build eredetét igazoló adatokat is figyelembe veszi. Ha a listán védett digest szerepel, a törlés elmarad. Egyébként az action törli a felesleges verziókat, majd a CI újra ellenőrzi az image-eket. A workflow futása közben ne módosítsd kézzel a tageket.

### A GHCR beállítása és hibaelhárítás

- **Első közzététel.** Nyilvános repositoryhoz is tartozhat privát csomag. Az első sikeres feltöltés után a **Packages → backupeverything → Package settings → Danger Zone → Change visibility** menüben válaszd a **Public** lehetőséget. Így bejelentkezés nélkül is letöltheted az image-eket. [A GitHubon ezt a módosítást nem lehet visszavonni.](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-your-personal-account)
- **`manifest unknown`.** Vesd össze a `docker compose config --images` kimenetét a csomag tagjeivel. Nézd meg, hogy a CI már közzétette-e a választott image-et. Első telepítéskor az aktuális taget használd. Helyi build vagy sikeres pull request után még nem kerül új tag a GHCR-be.
- **`unauthorized` vagy `denied` letöltéskor.** Ellenőrizd a csomag láthatóságát. Nyilvános csomagnál a `docker --config "$(mktemp -d)" pull ghcr.io/redakker/backupeverything:latest-legacy` paranccsal a mentett bejelentkezési adatok nélkül próbálhatod ki a letöltést. A parancs végén a saját környezetedhez tartozó taget add meg.
- **A CI nem tud feltölteni vagy törölni.** Ellenőrizd, hogy a csomag össze van-e kapcsolva a `redakker/backupeverything` repositoryval, majd nézd meg a **Package settings → Manage Actions access** beállításait. A feltöltéshez és a törléshez a workflow a beépített `GITHUB_TOKEN`-t használja `packages: write` jogosultsággal. [A verziók törléséhez a repositorynak adminjog kell a csomaghoz.](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-in-a-github-actions-workflow) Ha csak a törlés hibázott, az új image-ek már elérhetők lehetnek.

## Interaktív konfigurációszerkesztő

**Ha Dockert használsz, érdemes itt kezdened.** Mentsd a [kész image-hez tartozó Compose-fájlt](docker-compose.image.example.yaml) `docker-compose.yaml` néven a telepítési könyvtárba, és válaszd ki az image-et a `.env` fájlban a fentiek szerint. Ha van már `config.yaml` fájlod, hagyd mellette. Új telepítésnél a szerkesztővel már az első indítás előtt elkészítheted. A hoston elég a Docker és a Compose. Mindkét image tartalmazza a szerkesztőt és az ellenőrzéshez szükséges eszközöket, így a repository klónozását és a script külön letöltését is kihagyhatod.

```bash
docker compose run --rm configurator
```

A Compose a szolgáltatás nevéből tudja, hogy ehhez a futáshoz engedélyeznie kell a `tools` profilt. A sima `docker compose up -d` kihagyja a szerkesztőt. A szerkesztő eléri a hálózatot az SSH-kapcsolatok beállításához és ellenőrzéséhez. Kilépéskor a konténere megszűnik. Akkor is használhatod, ha a `backup` áll, és akkor is, ha éppen fut.

Ha régebbi Compose-fájlod van, másold át a hozzá illő példából a `configurator` szolgáltatást, és tölts le egy olyan image-et, amelyikben már benne van a szerkesztő. Ha a repositoryból dolgozol, a két szolgáltatás ugyanazokkal a beállításokkal épül. A forráskód frissítése után a `docker compose run --rm --build configurator` paranccsal építheted újra és indíthatod el a szerkesztőt.

### Mentési feladatok létrehozása és módosítása

Az alábbi rövidített példa az első feladat felvételét mutatja. Az útvonalakat a host kiválasztott gyökérkönyvtárán belül add meg.

```text
 BACKUPEVERYTHING  /  Configuration Editor
 Configuration  /config/config.yaml
 Project        backup-everything
 Backend        Docker / legacy
 Backup jobs    0 configured / 0 enabled
 Status         No unsaved changes
 Validation     New draft

 MAIN MENU
   1. General settings
   2. Scheduler settings
   3. Logging settings
   4. MQTT settings
   5. Default job settings
   6. Manage backup jobs
   7. Validate configuration
   8. Preview configuration and changes
   9. Save configuration
  10. SSH Connections
   0. Exit
Select an option > 6
Job number or action > a

 CREATE BACKUP JOB / Step 1 of 5 - Job name
Unique job name > documents
Schedule type > 7
Time (HH:MM) > 03:00
[SUCCESS] Schedule configured in draft. Daily at 03:00 (0 3 * * *)
First source file or directory > /srv/documents
Another source path, e to edit, Enter to finish >
Mirror destination > /mnt/backup/documents
Add job to draft? (y / a advanced / :b back / n cancel) > y
[SUCCESS] Job 'documents' added to the draft.
```

- Soronként egy forrást írj be. Az utolsó után üres sorban nyomj Entert. Választhatsz percenkénti, óránkénti, napi, heti vagy havi ütemezést, megadhatod a lépésközt, és saját ötmezős cron kifejezést is írhatsz. Az óránkénti lépésközt a cron minden nap éjféltől számolja. Az időzónát a **General settings** menüben ellenőrizd.
- Az összesítésnél az `a` gombbal éred el a további beállításokat. Meglévő feladathoz válaszd a **6**-os menüpontot, majd a feladat sorszámát. Itt állíthatod be a forrásokat és a mountok védelmét, a tükörkönyvtár létrehozását (`15`), a kizárásokat, a szinkronizálást és a törlést, az archiválást, a helyi és SSH-s másolatokat, valamint az elő- és utóparancsokat. A hiányzó célkönyvtárakat készítsd elő, vagy ahol lehet, célonként engedélyezd a létrehozásukat a `force` beállítással. A szerkesztő nem hoz létre mentési könyvtárakat.
- A feladatlistában a `c` gombbal készíthetsz másolatot egy feladatról. Az új feladat letiltva indul, de már így is külön tükörkönyvtár kell neki. Nézd át az örökölt archívum- és másolati célokat is, mert az írható útvonalak nem fedhetik egymást. Az `m` gombbal módosíthatod a sorrendet.
- Enterrel megtarthatod az aktuális értéket. A `0` elfogadja a menüben végzett módosításokat és visszalép. A `:b` visszalép, a `:c` elveti az adott menüben vagy a varázslóban végzett módosításokat. A `:u` törli az opcionális beállítást, a `:i` visszaállítja az öröklést. Ha magát a `:c` szöveget szeretnéd beírni, duplázd meg az első kettőspontot (`::c`). Listában sorszámmal szerkeszthetsz egy elemet, az `a` újat vesz fel, az `m` áthelyez, az `r` eltávolít. Ahol lehet üres a lista, az `x` kifejezetten üres listát állít be.
- Az **5**-ös menüpontban a közös alapértékeket módosíthatod. A beágyazott beállításokat mezőnként írhatod felül. Ha egy feladatnál szerkesztesz egy örökölt listát, a teljes lista helyére saját lista kerül. Az `exclude: []` például minden kizárást megszüntet ennél a feladatnál, a `:i` újra érvénybe lépteti az örökölt mintákat. Az alapértékek módosítása után nézd meg, melyik érték honnan származik és mi érvényesül a feladatnál.
- Többsoros parancshoz írj `:m`-et, a végén pedig külön sorba `:end`-et. A `::end` szövegből `:end` lesz. Ha a parancs végén is kell sortörés, hagyj egy üres sort a lezárás előtt. A parancsot a szerkesztő változtatás nélkül tárolja. Később a mentést végző szolgáltatás jogosultságaival fut majd. Az MQTT-hitelesítést külön készítsd elő. Csak a változók nevét vagy a fájlok útvonalát add meg. A szerkesztő nem olvassa ki a hivatkozott titkokat, nem futtat parancsokat a konfigurációból, és nem kapcsolódik a brokerhez. SSH-n csak a kapcsolat beállításakor, tesztelésekor és a távoli cél ellenőrzésekor lép be.
- A főmenü **7**-es pontja a mentőprogram sémája és útvonalszabályai alapján ellenőrzi a szerkesztett konfigurációt, az időzónát is megvizsgálja, az ütemezést pedig a Supercronic ellenőrzi. A **8**-as pontban áttekintheted a változásokat, a tényleges beállításokat és a feladatokat. A nyers YAML-ban a parancsok is látszanak, ezért a megjelenítéshez külön megerősítés kell. A **9**-es pont mentés előtt újra ellenőriz és jóváhagyást kér. A **0**-val kiléphetsz. Ha van még el nem mentett módosításod, mentheted, elvetheted vagy folytathatod a szerkesztést. A YAML-t továbbra is módosíthatod kézzel.

### Mentés és a változások érvényesítése

Alapbeállításokkal a szerkesztőben látható `/config/config.yaml` fájlt a hoston **a Compose-fájl mellett, `config.yaml` néven** találod. A **9**-es menüpontban erősítsd meg a mentést az `y` billentyűvel. Várd meg a `[SUCCESS] Configuration saved to /config/config.yaml` üzenetet. A sikeres ellenőrzés után a módosításaid még csak a memóriában vannak. Ha nem sikerül menteni, kilépés előtt a **8 → 1** menüpontban megnézheted a teljes YAML-t. Vigyázz, a parancsokban érzékeny adatok is lehetnek. Ha elveted a módosításokat vagy megszűnik a konténer, az el nem mentett változások elvesznek.

Olyan írható könyvtárat válassz, amelyhez csak megbízható felhasználók férnek hozzá. A zároláshoz, a privát ideiglenes fájlokhoz, a biztonsági másolathoz és az atomi fájlcseréhez a teljes könyvtárat mountolni kell. Alapbeállításokkal a konténer a konfiguráció mellett lévő fájlokhoz is hozzáfér, köztük a `.env`-hez és a Compose-fájlhoz. A szerkesztő ezeket érintetlenül hagyja. A saját SSH-kulcsaidat tartsd máshol. A mentéshez létrehozott kulcsok a közös `data/ssh` könyvtárba kerülnek. A `backup` továbbra is csak olvasásra kapja meg a konfigurációs fájlt.

**WSL és külön konfigurációs könyvtár.** WSL alatt a `/mnt` alá csatolt Windows-meghajtókon előfordulhat, hogy a fájlrendszer akkor is `0777` jogosultságot jelez, ha csak a tulajdonosnak adtál hozzáférést. A szerkesztő ilyenkor nem írja ki a konfigurációt. A forráskód maradhat a Windows-meghajtón. A repository gyökerében lévő és a kész image-hez tartozó Compose-fájlban is megadhatsz a két szolgáltatásnak egy közös könyvtárat a Linux fájlrendszerén. A könyvtárnak indításkor már léteznie kell. Új telepítésnél futtasd a következő parancsokat a Compose-fájl könyvtárából.

```bash
export BACKUP_CONFIG_DIR="$HOME/.config/backupeverything"
mkdir -p -m 700 "$BACKUP_CONFIG_DIR"
docker compose run --rm configurator
```

Ha helyben módosítottad a forráskódot, az utolsó parancs helyett a `docker compose run --rm --build configurator` paranccsal indítsd a szerkesztőt. A fájlt a hoston a `$BACKUP_CONFIG_DIR/config.yaml` útvonalon találod. A további Compose-parancsoknál is legyen beállítva a változó. A Compose-fájl melletti `.env`-be is beírhatod a `BACKUP_CONFIG_DIR=/home/youruser/.config/backupeverything` sort a saját könyvtárad teljes útvonalával. A beállítás nem helyezi át a fájlokat. Ha már van konfigurációd, váltás előtt másold át biztonságosan. A külön mountokat használó példák továbbra is a saját könyvtárukban keresik a fájlt. Natív futtatáskor add meg a `--config "$BACKUP_CONFIG_DIR/config.yaml"` kapcsolót.

A Compose alapból az image-ben beállított felhasználóval, rootként indítja a szerkesztőt. Az új fájl jogosultsága `0600`, konténerben rootként létrehozva a mountolt könyvtár UID-jét és GID-jét kapja. Meglévő fájlnál a tulajdonos és a jogosultságok a csere után és az időbélyeges másolaton is megmaradnak. Ha ez nem sikerül, ellenőrizd a fájl és a könyvtár jogosultságait. A kulcsok kezeléséhez a mentéssel azonos felhasználót válaszd. Ha csak a YAML-t szerkeszted, a saját Linux-felhasználóddal is indíthatod.

```bash
docker compose run --rm --user "$(id -u):$(id -g)" configurator
```

Módosításkor a korábbi fájl ugyanabba a könyvtárba kerül, például `config.yaml.bak.20261215-232000` néven. Névütközéskor sorszámot is kap. A másolatokat védd az illetéktelen hozzáféréstől, és gondoskodj a takarításukról. Változtatás nélkül a fájl érintetlen marad. A mentéshez rendes fájl, könyvtáron működő `flock`, hard link és atomi átnevezés kell. Kerüld a szimbolikus linkeket, a több néven elérhető konfigurációs fájlokat és azokat a fájlrendszereket, amelyek nem őrzik meg a Unix-jogosultságokat.

A közös könyvtár zárolását a szerkesztő többi példánya figyelembe veszi, más programok viszont figyelmen kívül hagyhatják. Ütközéskor nyisd meg újra a konfigurációt, és egyeztesd a módosításokat. Hibás YAML, nem támogatott tag, horgony vagy alias esetén előbb javítsd kézzel a fájlt, vagy állíts vissza egy ellenőrzött másolatot. A formázás és a megjegyzések helye változhat, különösen átrendezéskor vagy a YAML újragenerálásakor.

A külön futó szerkesztőkonténerből nem látszanak a host adatkönyvtárai. A sikeres ellenőrzésből nem derül ki, hogy rendben vannak-e a mountok, a jogosultságok és a hitelesítés, van-e elég hely, illetve sikerül-e a mentés és a visszaállítás. Ellenőrizd a tényleges környezetet, és különösen törlés engedélyezése előtt nézd át a dry-run kimenetét.

A szerkesztő nem indítja újra a szolgáltatást. Első telepítéskor a konfiguráció mentése és a könyvtárak előkészítése után futtasd a hoston az alábbi parancsot.

```bash
docker compose up -d backup
```

Meglévő telepítésnél **hozd létre újra a konténert**. Az atomi csere után a külön fájlként mountolt konfiguráció még a régi inode-ra mutathat, az ütemező pedig az induláskor készített snapshotot használja. Egy sima újraindítással így kimaradhat a változás. A `run_on_startup` beállítású engedélyezett feladatok azonnal elindulhatnak.

```bash
docker compose up -d --force-recreate backup
docker compose ps backup
docker compose logs --tail=80 backup
```

### Közvetlen Docker-indítás és natív Linux

A konfiguráció könyvtárából futtasd a két parancs egyikét. Az első a modern, a második a legacy image-et használja. A konténerben a `/config` erre a könyvtárra mutat, így a fájl és a korábbi változatok a konténer törlése után is megmaradnak. A Docker és a Compose a pull policy szerint letöltheti a hiányzó image-et. A letöltéshez a Docker daemonnak el kell érnie a registryt.

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest \
  --config /config/config.yaml
```

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest-legacy \
  --config /config/config.yaml
```

Linuxon közvetlenül is elindíthatod az [önálló Bash scriptet](backupeverything-config.sh). Alapból a script tényleges helye mellett keresi a fájlt, akkor is, ha másik könyvtárból indítod.

```bash
./backupeverything-config.sh
bash backupeverything-config.sh
./backupeverything-config.sh --config /srv/backup/config.yaml
NO_COLOR=1 ./backupeverything-config.sh
./backupeverything-config.sh --help
```

Az indításhoz elég a Bash 4.4. A helyi szerkesztéshez kell a mentőprogram megfelelő verziója a script melletti `scripts/lib` könyvtárral, vagy egy kompatibilis `backup` a `PATH`-on. Szükség van még a Mike Farah-féle yq v4-re, legalább 1.6-os jq-ra, a Supercronicra, a tzdata, GNU coreutils és util-linux csomagokra, valamint a cmp parancsra. A mentés összes függőségét a [natív futtatásnál](#futtatás-közvetlenül-linuxon) találod. Közvetlen Linux-útvonalakhoz állítsd be a `HOST_ROOT=''` értéket. A kézi indítás a következő alkalommal már az új fájlt olvassa. A felügyelt ütemezőt indítsd újra, hogy frissüljön a snapshot.

Ha csak a scriptet töltötted le, vagy hiányzik valamelyik eszköz, a teljes szerkesztés futhat a kiválasztott helyi Docker image-ben. A szerkesztő a mentéshez hasonlóan alapból rootként fut a konténerben, és a konfiguráció könyvtára alatti `data` könyvtárat csatolja a `/data` útvonalra. A hiányzó image letöltéséhez az indító megerősítést kér. A `BACKUP_IMAGE` értékét exportáld a shellben, vagy írd be közvetlenül a konfiguráció könyvtárában lévő `.env` fájlba. A shellben megadott értéknek van elsőbbsége. Debian 9-en használd a legacy taget. A kész image-es telepítés alapértéke `latest-legacy`. Összetettebb Compose-helyettesítéseknél exportáld a feloldott értékeket, vagy indítsd a szerkesztőt a Compose-zal. A script nem futtatja a `.env` tartalmát. Ha egyik módon sem tudja ellenőrizni a konfigurációt, mentés nélkül kilép.

A `--no-color` kapcsolóval, a `NO_COLOR` változóval vagy a `TERM=dumb` beállítással kikapcsolhatod a színeket. Átirányított be- vagy kimenetnél a színezés automatikusan kikapcsol. A kilépési kód `0` szabályos kilépéskor és a módosítások elvetésekor, `1` fájlhiba vagy megszakadó bemenet (EOF), `2` hibás paraméterezés, `3` hiányzó futtatási környezet, `130` SIGINT és `143` SIGTERM esetén. Ha a konténer el sem indul, a Docker saját hibakódot adhat.

## Gyorsindítás

### Telepítés

A telepítéshez Docker és Docker Compose kell egy Linux gépen. Klónozd a repositoryt, majd a projekt gyökerében másold a minimális példát `config.yaml` néven.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Konfiguráció

A `config.yaml`-ban állítsd be a forrásokat (`sources`), a célt (`destination`) és az ütemezést (`schedule`). A helyi útvonalakat `/` jellel kezdd. Ezeket a program a host kiválasztott gyökérkönyvtárán belül értelmezi.

```yaml
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/backupeverything/source
    destination: /srv/backupeverything/backups/documents
    # force: true
```

Mire a feladat elindul, a forrásoknak létezniük kell. A célkönyvtárat hozd létre előre, vagy engedélyezd a feladatnál a létrehozását a `force: true` beállítással. Ha a célkönyvtár már megvan, a program azon belül létrehozza a mentéshez szükséges fájlokat és alkönyvtárakat.

Az alapértelmezett Compose-fájl a host teljes `/` könyvtárát írhatóan mountolja. Ha a konténernek csak a host egy részére van szüksége, az `.env` fájlban szűkítsd a mountot.

```dotenv
BACKUP_HOST_ROOT=/mnt
```

A YAML-ban továbbra is `/srv/photos` szerepel, de a konténer a hoston már a `/mnt/srv/photos` könyvtárat látja ezen az útvonalon. Ellenőrizd, hogy a konténer olvashatja a forrást és írhat a célba.

### A szolgáltatás indítása

```bash
docker compose up -d --build
```

A Docker Compose read-only módban mountolja a `config.yaml` fájlt. Egy külön named volume tárolja a mentések állapotát és alapértelmezés szerint a futások logjait. A példában szereplő mentési feladat óránként, egész órakor fut, UTC szerint.

### Docker Engine 19.03

A régi környezethez készült build célplatformja az amd64-es Debian 9, Linux 4.9 kernellel, Docker Engine 19.03.15-tel (API 1.40) és Docker Compose v2.20.3-mal. Add hozzá a következő sort a Compose-fájl melletti `.env`-hez. Akkor is itt add meg, ha a külön mountokat használó példák egyikét telepíted.

```dotenv
BACKUP_BASE_IMAGE=rockylinux/rockylinux:8
```

Használd a Docker klasszikus builderét, és az image újraépítésekor mindig töltsd le a friss csomagokat. A konténert az alapértelmezett seccomp profillal futtasd.

```bash
DOCKER_BUILDKIT=0 docker compose build --pull --no-cache backup
docker compose up -d --no-build
```

Újabb Docker hoston hagyd ki a `BACKUP_BASE_IMAGE` beállítást. Így az alapértelmezett Debian Trixie image épül fel. Az alapimage és a Docker CLI kiválasztásáról a [DESIGN.md](DESIGN.md#docker-builds) ír bővebben.

### Az első mentés ellenőrzése

Megvárhatod az első ütemezett futást, vagy kipróbálhatod a mentést kézzel a projekt gyökérkönyvtárából.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

A dry-run a forrásokat és a célokat ellenőrzi, és közben semmit sem hoz létre. A tényleges futás után keresd a `status=success` állapotot.

### Kipróbálás mintaadatokkal

Ha a saját adataid helyett egy mintafájllal próbálnád ki a mentést, használd a mellékelt minimális YAML-t. Hozd létre hozzá ezt a külön könyvtárfát a projekten belül.

```bash
demo="$PWD/demo-host/srv/backupeverything"
mkdir -p "$demo/source" "$demo/backups/documents"
printf 'Hello from the source\n' > "$demo/source/hello.txt"
realpath demo-host
```

Az `.env` fájlban állítsd a `BACKUP_HOST_ROOT` értékét a parancs által kiírt útvonalra, majd indítsd el a szolgáltatást. Az első mentés után hasonlítsd össze a mintafájlt a tükörben lévő másolatával.

```bash
sudo cmp "$demo/source/hello.txt" \
  "$demo/backups/documents/srv/backupeverything/source/hello.txt"
```

### További beállítások

A [gyakorlati példák](#gyakorlati-példák) között találsz többfeladatos konfigurációt, archiválást, külső meghajtóra és távoli gépre készülő másolatokat, adatbázis-mentést és monitorozást. A példákban csak a szükséges könyvtárakat mountolja a Compose, a forrásokat read-only módban. Alapbeállításnál a program legalább 1024 MiB szabad helyet vár a mentés fájlrendszerén.

<details>
<summary>A teljes Compose-fájl</summary>

```yaml
services:
  backup:
    build: &runtime
      context: .
      target: runtime
      args:
        BACKUP_BASE_IMAGE: ${BACKUP_BASE_IMAGE:-debian:trixie-slim}
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      HOST_ROOT: /host
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_HOST_ROOT:-/}"
        target: /host
        bind:
          create_host_path: false
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}/config.yaml"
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

  configurator:
    build: *runtime
    profiles: [tools]
    entrypoint: ["/usr/local/bin/backup-config"]
    command: ["--config", "/config/config.yaml"]
    environment:
      TERM: ${TERM:-xterm}
      NO_COLOR:
      BACKUP_HOST_ROOT: "${BACKUP_HOST_ROOT:-/}"
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}"
        target: /config
        bind:
          create_host_path: false
    read_only: true
    tmpfs: [/tmp]
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER]
    healthcheck:
      disable: true
    logging: {driver: "none"}
    stdin_open: true
    tty: true
    restart: "no"

volumes:
  state:
```

</details>

## Így működik a mentés

1. Induláskor a szolgáltatás ellenőrzi a konfigurációt, és privát snapshotot készít róla. Létrehozza és ellenőrzi a crontabot, lefuttatja az indulásra beállított feladatokat, majd elindítja a Supercronicot az előtérben.
2. A program először megszerzi az adott feladat lockját, majd alapértelmezés szerint a globális lockra vár. Megnyitja a futás logját, rögzíti a `running` állapotot, ellenőrzi az elsődleges célt, és lefuttatja a beállított előparancsokat.
3. Szinkronizálás előtt újra ellenőrzi a célt, és végignézi az összes forrást. Minden forrás a saját alkönyvtárába vagy fájljába kerül a tükörben. Alapértelmezés szerint a forrásból már eltűnt fájlok a tükörben maradnak.
4. Ha archívumra van szükség, a program a feladathoz tartozó tükrözött fájlokat és könyvtárakat tömöríti, majd ellenőrzi az archívumot. Ezután egymástól függetlenül elkészíti a beállított másolatokat. SSH-n közvetlenül rsync-kel is átmásolhatod az adatokat.
5. Az utóparancsok akkor indulnak, ha az elsődleges szinkronizálás és az esetleges elsődleges archiválás sikerült. Ha az utóparancsok sikeresek, a program minden olyan célon érvényesíti a megőrzési szabályt, amelyre ellenőrzött archívum került. Végül rögzíti a futás állapotát. Részleges vagy sikertelen futásnál az utolsó siker időpontja nem változik.

Az rsync a normál fájlok mérete és módosítási ideje alapján dönti el, hogy melyiket kell újramásolni. Másoláskor megőrzi a jogosultságokat és a módosítási időt, a tulajdonosokat pedig numerikus azonosítóval kezeli. A forráskönyvtárban talált szimbolikus linket linkként másolja át. Az eszközfájlokat, a socketeket és a többi speciális fájlt kihagyja. A tulajdonos megtartása a futtató felhasználó jogosultságaitól és a cél fájlrendszerétől függ.

A hard linkek, az ACL-ek és a kiterjesztett attribútumok megőrzését külön kapcsolhatod be. Az rsync egy-egy könyvtár átvitelén belül tudja megtartani a hard linkeket. Sem a megadott forrásútvonal, sem a tükör gyökérkönyvtárának útvonala nem tartalmazhat szimbolikus linket. Ez akkor is érvényes, ha a forrás egyetlen fájl.

### Könyvtárszerkezet és kizárások

Alapértelmezés szerint a tükörben megmaradnak a szülőkönyvtárak is. Ha a `/srv/photos` és a `/home/alex/notes` forrást a `/srv/backup/mixed` alá mented, ezt kapod.

```text
/srv/backup/mixed/
├── home/alex/notes/
└── srv/photos/
```

A `preserve_path: false` beállítással mindkét könyvtár közvetlenül a tükör gyökerébe kerül.

```text
/srv/backup/mixed/
├── notes/
└── photos/
```

Mindkét elrendezés megtartja a forráskönyvtár nevét, akkor is, ha a megadott útvonal végén perjel van. Ha egyetlen fájlt adsz meg forrásnak, a program közvetlenül a hozzá tartozó célfájlba másolja. Rövidített elrendezésnél egy feladaton belül két forrás neve nem egyezhet. Ha megváltoztatod az elrendezést vagy a források listáját, az ellenőrzésig hagyd meg a tükör régi tartalmát. Ha kiveszel egy forrást a listából, az addig mentett tartalma a tükörben marad.

Az `exclude` alá rsync-mintákat írhatsz, amelyek minden könyvtárként megadott forráson belül külön érvényesek. A `".git/"` bárhol illeszkedik, a `"/cache/***"` a forrás gyökerében lévő teljes `cache` alkönyvtárat jelöli, a `"*.tmp"` pedig az ideiglenes fájlnevekre illeszkedik. A fájlként külön felsorolt forrás minden esetben bekerül a mentésbe. Alapértelmezés szerint a program a tükörben már ott lévő kizárt fájlokat sem törli. Az archívum a tükör kijelölt útvonalaiból készül, ezért az ezeken az útvonalakon maradt régi vagy kizárt fájlok is bekerülhetnek.

A `sync.delete: false` megtartja a tükörben azokat a fájlokat, amelyeket a forrásból időközben töröltél. A `sync.delete: true` ezeket a tükörben is törli, az adott forráshoz tartozó alkönyvtárra korlátozva a műveletet. Mielőtt egy meglévő tükrön bekapcsolod a törlést, dry-runban nézd meg a `*deleting` sorokat.

Ha egy kötelező forrás hiányzik, a feladat még a szinkronizálás előtt leáll. Az átvitel csak az rsync 0-s kilépési kódjával számít sikeresnek. A 23-as kód részleges átvitelt jelent, a 24-es pedig azt, hogy egy forrásfájl futás közben eltűnt. Működő rendszeren ez előfordulhat, mert a fájlrendszer mentés közben is változhat. Ha később hiba történik, a már végrehajtott fájlfrissítések és törlések megmaradhatnak.

## A host fájlrendszere és a mountok

A Compose a `BACKUP_HOST_ROOT` változóval kiválasztott hostkönyvtárat a konténer `/host` útvonalára mountolja. A YAML helyi útvonalai `/` jellel kezdődnek, de a konténer ezen a mounton belül keresi őket. Ehhez a program a `HOST_ROOT=/host` alapján hozzáteszi a `/host` előtagot. Az alapbeállításnál a YAML-ban ugyanazokat az abszolút útvonalakat használhatod, mint a hoston. Közvetlen Linux-futtatáskor a `HOST_ROOT=''` beállítással a YAML útvonalai közvetlenül a host `/` könyvtárából értendők.

| Útvonal a `config.yaml`-ban | Útvonal a hoston alapbeállításnál | Útvonal a hoston `BACKUP_HOST_ROOT=/mnt` mellett |
| --- | --- | --- |
| `/srv/photos` | `/srv/photos` | `/mnt/srv/photos` |
| `/backup/photos` | `/backup/photos` | `/mnt/backup/photos` |

Ugyanez érvényes a beállított logkönyvtárakra, a helyi másolatokra, az archívumok könyvtáraira, a mountok ellenőrzésére és a hitelesítő adatokat tartalmazó fájlokra. Az SSH-célok útvonala a távoli gépen értendő.

A mount gyökérkönyvtárának már léteznie kell. A konténer a mounton belül mindenhová írhat, ahová van jogosultsága. Ezt szűkítheted egy kisebb gyökérkönyvtárral, vagy külön bind mountokkal a read-only forrásokhoz és az írható célokhoz. Az utóbbira a projekt példái között találsz mintát. A konténeroldali célútvonalat a `/host` előtagból és a YAML-ban használt útvonalból állítsd össze, és add meg a `bind.create_host_path: false` beállítást. Indítás előtt készítsd elő a mountok gyökérkönyvtárait. A `force: true` beállítású feladat egy már létező, írható bind mounton belül létrehozhatja a saját célkönyvtárát. [Docker bind mountok](https://docs.docker.com/engine/storage/bind-mounts/)

Ha a mount gyökere megváltozik, vagy lecseréled a konfigurációs fájlt, hozd létre újra a konténert a `docker compose up -d --force-recreate backup` paranccsal. Ha a már mountolt YAML-fájlba közvetlenül írsz, elég újraindítani a szolgáltatást a módosítások betöltéséhez.

### Külső meghajtók és hálózati megosztások

Ha egy meghajtó vagy megosztás nincs felcsatolva, a Docker bind mountja az alatta lévő, rendszerlemezen található könyvtárra mutathat. Tartsd meg a `bind.create_host_path: false` beállítást minden ilyen mountnál, és minden olyan bind mountnál, ahol számít, melyik fájlrendszert látja a konténer. A hoston ellenőrizd, hogy a megfelelő fájlrendszer van-e felcsatolva, majd hozz létre rajta egy egyedi jelzőfájlt, például a `/mnt/backup-ssd/.backupeverything-drive` fájlt.

Add meg a `required_mount` és a `sentinel` mezőt minden olyan forrásnál, tükörnél, archívumnál vagy helyi másolatnál, amely ezt a fájlrendszert használja. Dockerben a konténernek pontosan azt a csatolási pontot kell látnia, és ugyanazon a mounton a jelzőfájlnak is egyeznie kell. Linuxon közvetlen futtatáskor a pontos csatolási pont jelzőfájl nélkül is ellenőrizhető. A `sentinel` önmagában is használható. Ilyenkor a jelzőfájl ugyanazon a mounton legyen, mint az adat. [Példa külső meghajtóra](examples/external-drive/README.md)

A Docker alapbeállításánál a bind mountok nem veszik át a host későbbi mountműveleteit. Ha a hoston a konténer indítása után csatolsz fel vagy újra egy fájlrendszert, a konténer még a régi mountot vagy az alatta lévő könyvtárat láthatja. A `findmnt --mountpoint /mnt/backup-ssd` paranccsal a hoston ellenőrizd a mountot, majd hozd létre újra a konténert. A jelzőfájl azt azonosítja, amit a konténer lát. A hoston eközben változhatott a csatolt fájlrendszer.

A program az átviteli könyvtárfán belül elutasítja a beágyazott mountokat. Azt is kiszűri, ha külön bind mounton át megadott útvonalak valójában átfednek ugyanazon a fájlrendszeren. Ha valamelyik forrásban beágyazott mount van, adj meg szűkebb forráskönyvtárakat.

## Mentési feladatok és ütemezés

Minden feladathoz egy szabványos, ötmezős cron kifejezést adj meg. A sorrend perc, óra, a hónap napja, hónap és a hét napja. Ha eltérő időpontokban szeretnél menteni, hozz létre külön feladatokat saját célkönyvtárral.

| Cron kifejezés | Mikor fut? |
| --- | --- |
| `*/5 * * * *` | Ötpercenként |
| `*/30 * * * *` | Egész órakor és félkor |
| `0 * * * *` | Óránként, egész órakor |
| `0 */2 * * *` | Kétóránként, egész órakor |
| `0 3 * * *` | Naponta 03:00-kor |
| `0 4 * * 0` | Vasárnap 04:00-kor |
| `0 3 1 * *` | Minden hónap első napján 03:00-kor |

Az ütemezés módosításához írd át a feladat `schedule` mezőjét, ellenőrizd a konfigurációt, majd indítsd újra a szolgáltatást vagy hozd létre újra a konténert. A letiltott feladatok kimaradnak a crontabból, az induláskori mentésből és a `--all` futtatásból. Az engedélyezett feladat a `run_on_startup: true` beállítással minden újraindításkor egyszer lefut, még a Supercronic indulása előtt. A szolgáltatás nem pótolja az elmaradt futásokat.

A Supercronic, a logok, az állapotadatok és az MQTT-időbélyegek ugyanazt az időzónát használják. Óraátállításkor egy helyi időpont kimaradhat vagy kétszer fordulhat elő. Használj UTC-t, ha ezt el akarod kerülni.

A program először a mentési feladat saját lockját szerzi meg, majd alapértelmezés szerint a globális lockra vár. Ha ugyanaz a feladat már fut vagy futásra vár, a második indítást kihagyja. Alapbeállításnál a különböző feladatok is megvárják egymást. A `scheduler.parallel_jobs: true` a külön indított, független feladatoknak enged párhuzamos futást. A `--all` és az induláskori futtatás a konfigurációban megadott sorrendben, egyesével indítja a feladatokat.

A lockfájlok a mentés privát, tartós állapotkönyvtárában vannak. A lock akkor szabadul fel, amikor az utolsó olyan folyamat is kilép, amely még nyitva tartotta a hozzá tartozó fájlleírót. A program egy példányt támogat ugyanazokkal a célokkal és állapotadatokkal. Ha több példányt telepítesz, mindegyiknek adj saját könyvtárakat, külön volume-ot az állapot tárolására és külön MQTT-topicokat.

Leállításkor a Supercronic bevárja az aktív feladatokat. A `stop_grace_period` értékét a mentések futási idejéhez igazítsd. Ha egy feladat közvetlenül SIGTERM vagy SIGINT jelzést kap, leállítja a felügyelt műveletet, és lehetőség szerint rögzíti a megszakítást. A konténer kényszerített leállítása hiányos tükröt vagy részlegesen megírt fájlt hagyhat hátra. Újraindításkor a szolgáltatás a korábbi `running` bejegyzést `failed` állapotra állítja `JOB_INTERRUPTED` hibakóddal, ha a feladat lockja már szabad.

## Gyakorlati példák

Minden példához tartozik egy teljes Compose-fájl, mentési konfiguráció, minta a környezeti változókhoz és használati útmutató. Használhatod a megadott útvonalakat, vagy mindkét YAML-fájlt átállíthatod a saját adataidra. Indítás előtt hozd létre a mountokhoz szükséges könyvtárakat, és készítsd elő a példában felsorolt külső erőforrásokat.

| Példa | Mit mutat be? |
| --- | --- |
| [Egy könyvtár mentése](examples/minimal/README.md) | Óránkénti helyi mentés kézi ellenőrzéssel |
| [Több forrás](examples/multiple-sources/README.md) | Két forráskönyvtár mentése teljes és rövidített útvonallal |
| [Külön ütemezett mentések](examples/multiple-jobs/README.md) | Dokumentumok 30 percenként, alkalmazás kétóránként, rendszerbeállítások hetente |
| [Kizárások és törlés](examples/exclusions/README.md) | A forrás gyökerére írt minták és a tervezett törlések listázása dry-runban |
| [Tömörített archívumok](examples/archives/README.md) | Napi tar.gz-archívum, az öt legutóbbi példány megtartásával |
| [Külső meghajtó](examples/external-drive/README.md) | A csatolási pont és a jelzőfájl ellenőrzése, célonként külön megőrzési szabállyal |
| [Mentés távoli gépre SSH-n](examples/remote-backup/README.md) | SSH-kulcs beállítása, ideiglenes tar.gz fájl feltöltése, távoli archívumok megőrzése és közvetlen másolás rsync-kel |
| [Adatbázisok](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL és SQLite exportálása |
| [MQTT](examples/mqtt/README.md) | Opcionális hitelesítés az MQTT brokernél, állapotjelentések |
| [Home Assistant](examples/home-assistant/README.md) | Szenzorok, hibaértesítések és jelzés, ha elmarad a mentés |
| [Homelab](examples/homelab/README.md) | Több ütemezés, elő- és utóparancsok, tükrök, archívumok, meghajtóra és SSH-n készülő másolatok, TLS-es MQTT |

## Adatbázis-mentés és konzisztencia

Az elő- és utóparancsokat a program sorban futtatja a `bash -c` segítségével, a mentési folyamat környezetében. A `docker exec` paranccsal például az alkalmazáskonténerben már telepített adatbázisklienst is használhatod. Az exportot először ideiglenes fájlba írd a végleges dump könyvtárán belül. A fájlt csak akkor nevezd át a végleges névre, ha az export sikerült. A könyvtárat az exportáló konténerbe írhatóan, a mentést végző konténerbe read-only módban mountold. Így a mentés újra ellenőrizheti, majd átmásolhatja a kész dumpot. Ha az adat egy másik konténer belső útvonalán vagy egy Docker által kezelt volume-on van, külön tedd elérhetővé a mentést futtató konténernek.

A kapcsolódási adatokat tartsd privát klienskonfigurációban, `.pgpass` fájlban vagy titoktárolóban, illetve használd a már beállított helyi hitelesítést. Az exportálás módját úgy válaszd meg, hogy az adatok konzisztensen kerüljenek a mentésbe.

- A MariaDB/MySQL `--single-transaction` kapcsolója tranzakciós táblákhoz használható, ha export közben nem módosul a séma. Hangold össze a nem tranzakciós táblák írását az exporttal.
- A `pg_dump` egy PostgreSQL-adatbázist exportál. Ha a szerepkörökre és a táblaterekre is szükséged van, mentsd őket külön a `pg_dumpall --globals-only` paranccsal.
- Az SQLite parancssori kliensével a megnyitott kapcsolaton keresztül készíthetsz dumpot vagy adatbázismentést. Ha egy aktív adatbázis fájljait közvetlenül másolod, az adatok és a tranzakciós naplók különböző időpontokból származhatnak.

Ha egy előparancs hibát ad, alapértelmezés szerint leáll a feladat. A `continue_on_error: true` beállítással a program rögzíti a hibát, lefuttatja a következő parancsokat, és a mentés legfeljebb részleges eredményt kaphat. Egy hibás utóparancs sikertelenné teszi a futást, és az archívumok takarítása kimarad. Az utóparancsnál megadott `continue_on_error` csak azt teszi lehetővé, hogy a sorban utána következő utóparancsok lefussanak.

Az időkorlát alapból parancsonként 300 másodperc. A szabványos bemenet üres, de átirányítással vagy heredocból adhatsz neki bemenetet. Megszakításkor a program jelzést küld a helyi parancsfolyamatoknak. A Dockeren vagy más távoli szolgáltatáson át indított parancs a helyi kliens kilépése után is futhat. Az exportot úgy készítsd el, hogy biztonságosan meg lehessen ismételni.

A program a parancs szövegét kihagyja a logból, dry-runban pedig kitakarja. A parancs kimenete közvetlenül a futás és a konténer logjába kerül. Kerüld a hitelesítő adatok kiírását és a shell tracing bekapcsolását.

## SSH-kapcsolatok

A konténerben futó SSH-kliensnek saját home könyvtára van. Attól, hogy a hostról jelszó nélkül be tudsz lépni, a konténer még nem fér hozzá a privát kulcsodhoz és a már ellenőrzött hostkulcsokhoz. A szerkesztő és a mentést végző szolgáltatás ugyanazt a `./data:/data` mountot használja. Elég [a szükséges könyvtárakat csatolnod](examples/remote-backup/docker-compose.yaml), a host gyökérkönyvtárára és a saját `~/.ssh` könyvtáradra nincs szükség.

### Az első távoli mentés beállítása

A példában a mentés helyben **rootként** fut, a `backup.example.com` gépre viszont a **backupuser** felhasználóval lép be. A távoli gépen ehhez nem kell rootjog. Hozd létre előre a `/home/backupuser/backup` könyvtárat. A `backupuser` tudjon írni bele, és érje el a Basht, az rsync-et és a GNU coreutils parancsait.

1. Ha a [kész image-hez tartozó Compose-fájlt](docker-compose.image.example.yaml) használod, nyiss egy terminált a telepítési könyvtárban, és futtasd a `docker compose run --rm configurator` parancsot. A repositoryt nem kell klónoznod. A szerkesztőt [közvetlenül az image-ből](#közvetlen-docker-indítás-és-natív-linux) is indíthatod a `docker run -it` paranccsal. Régebbi telepítésnél frissítsd az image-et és a szerkesztő mountjait, és engedélyezd a hálózatot. Natív Linuxon a mentést végző felhasználóként, a mentéshez beállított `BACKUP_STATE_DIR` értékkel futtasd a `HOST_ROOT='' ./backupeverything-config.sh --config /srv/backup/config.yaml` parancsot. Legyen telepítve az `ssh`, az `ssh-keygen`, az `ssh-keyscan` és az `ssh-copy-id`.
2. Válaszd a **10 SSH Connections → 2 Add SSH connection** menüpontot. Add meg a kapcsolat nevét (`offsite`), a gép címét (`backup.example.com`), a portot (Enterrel 22) és a távoli felhasználó nevét (`backupuser`). A szerkesztő külön ED25519-kulcspárt hoz létre. A privát kulcsot nem védi jelmondat, így az ütemezett mentés felügyelet nélkül is lefuthat.
3. **Ellenőrizd a hostkulcs SHA256-ujjlenyomatát független forrásból.** Kérd el a rendszergazdától megbízható csatornán, vagy nézd meg a szerver konzolján. ED25519 esetén futtasd az `ssh-keygen -E sha256 -lf /etc/ssh/ssh_host_ed25519_key.pub` parancsot. Ha a szerkesztő más algoritmust jelez, az ahhoz tartozó nyilvános hostkulcsot ellenőrizd. A hálózaton lekért kulcs önmagában nem igazolja a szerver kilétét. Csak akkor fogadd el, ha az ujjlenyomat pontosan egyezik.
4. Olvasd el a jelszókezelésről szóló tájékoztatót, majd erősítsd meg a telepítést. Az `ssh-copy-id` felveszi a nyilvános kulcsot a `backupuser` engedélyezett kulcsai közé. Ehhez egyszer szükség lehet a távoli felhasználó jelszavára. Ezt közvetlenül az SSH-kliens kéri be a terminálon. A BackupEverything nem olvassa be és nem naplózza a jelszót, és sem a script, sem a konténer nem tárolja. Ha a szerver nem enged jelszavas belépést, kérd meg a rendszergazdát, hogy engedélyezze a `data/ssh/offsite/id_ed25519.pub` fájlban lévő kulcsot. Utána próbáld újra ugyanazzal a kapcsolattal.
5. A kapcsolat csak sikeres jelszó nélküli belépés után kerül a szerkesztett konfigurációba. Lépj vissza a **0**-val, majd a **6 Manage backup jobs** menüben hozz létre vagy válassz ki egy feladatot. A **11 Local and SSH copies → a → 2** után nevezd el a másolatot, válaszd ki az `offsite` kapcsolatot, és add meg a `/home/backupuser/backup` útvonalat. Itt is létrehozhatsz új kapcsolatot. Meglévő SSH-s másolatnál a **8 Select SSH connection** pontban válthatsz másikra. Visszalépéskor a szerkesztő ellenőrzi, hogy a távoli felhasználó be tud-e lépni a könyvtárba, és tud-e írni bele. Hiányzó könyvtárat nem hoz létre.
6. A főmenüben válaszd a **9 Save configuration** pontot, és erősítsd meg a mentést. Ha a szolgáltatás már fut, a `docker compose up -d --force-recreate backup` paranccsal érvényesítsd a változásokat. A natív ütemezőt a szolgáltatáskezelővel indítsd újra.

A mentett konfiguráció például így nézhet ki. Ebben a példában a helyi forrásnak és a tükörkönyvtárnak már léteznie kell.

```yaml
ssh_connections:
  offsite:
    host: backup.example.com
    port: 22
    username: backupuser

jobs:
  - name: documents
    schedule: "0 3 * * *"
    sources: [/srv/documents]
    destination: /mnt/backup/documents
    # A másoláshoz kulcsos SSH-hitelesítés kell. Előbb válaszd az SSH Connections > Add SSH connection menüpontot.
    # A szerkesztő telepíti és ellenőrzi a kulcsot. A kulcsokat a data/ssh alatt tárolja, a jelszót nem menti.
    copies:
      - name: nightly
        connection: offsite
        destination: /home/backupuser/backup
        retention_count: 14
```

A `connection: offsite` sort több feladatban is használhatod. Mindegyiknek külön távoli célkönyvtárat adj, és ügyelj arra, hogy az egyik se legyen a másik alatt. A korábbi `backup@vault:/srv/archives/photos` formánál hagyd ki a `connection` mezőt. Az ilyen másolatok továbbra is a futtatási környezet OpenSSH-beállításait, aliasait és kulcsait használják. A kapcsolat kiválasztásakor a teljes régi címet is beírhatod. A névvel felvett kapcsolatoknál a program figyelmen kívül hagyja a többi SSH-beállítást és az SSH-agentet. Kulcsot csak helyben, az interaktív szerkesztőből telepíthetsz. MQTT-n állapotjelentések és monitorozási adatok mennek ki, beállításokat és kulcsokat nem módosíthatsz rajta keresztül.

### A kulcsok védelme, a kapcsolat ellenőrzése és törlése

- **Tárolás.** Dockerben az `offsite` fájljai a Compose-fájl melletti `./data/ssh/offsite/` könyvtárban vannak akkor is, ha külön `BACKUP_CONFIG_DIR`-t adtál meg.  és `%` jelet, valamint a vezérlőkaraktereket kerüld, mert az OpenSSH vagy a telepítő külön értelmezheti őket. Az SSH-könyvtárak tulajdonosa a mentést végző felhasználó legyen, a jogosultságuk `0700`. Tartsd őket a mentési útvonalakon kívül. Védd az `id_ed25519` privát kulcsot (`0600`), az `id_ed25519.pub` és a `known_hosts` fájlt. A privát kulcs soha ne kerüljön titkosítatlan vagy nyilvánosan elérhető mentésbe. Frissítéskor őrizd meg a `data` könyvtárat. Ha törlöd, a helyi kulcsok elvesznek, és előfordulhat, hogy újra be kell állítanod a kapcsolatokat. A konfiguráció korábbi másolataiban sincsenek benne a kulcsok.
- **Ellenőrzés.** Az **SSH Connections** menü **1**-es pontja hálózati kapcsolat nélkül listáz, a **3**-as jelszókérés nélkül próbál belépni. Hitelesítési hibánál ellenőrizd a felhasználónevet, a portot, a fájlok tulajdonosát és jogosultságait, valamint a távoli `authorized_keys` tartalmát. Ha megváltozott a hostkulcs, előbb független forrásból győződj meg róla, hogy a megfelelő szervert érted el. Csak ezután állíts be új kapcsolatot. A szigorú ellenőrzést hagyd bekapcsolva. Könyvtárhiba esetén nézd meg az abszolút útvonalat, a szimbolikus linkeket, az írási jogot és azt, hogy az összes szülőkönyvtárba be tudsz-e lépni.
- **Törlés.** Először vedd ki a hivatkozásokat az alapértékekből és az összes feladatból, a letiltottakból is. Válaszd a **4 Remove SSH connection** pontot, erősítsd meg a törlést, majd mentsd a konfigurációt. Csak a helyi bejegyzés és a három hozzá tartozó fájl törlődik. Ha a hozzáférést is vissza akarod vonni, még törlés előtt azonosítsd a nyilvános kulcsot, majd töröld vagy töröltesd a hozzá tartozó sort a távoli felhasználó `~/.ssh/authorized_keys` fájljából. A szerkesztés megszakítása vagy a módosítások elvetése sem vonja vissza a már telepített kulcsot. Az elkészült kulcspár és a jóváhagyott hostkulcs megmarad, így ugyanazzal a névvel újra próbálkozhatsz.

## Archívumok, másolatok és megőrzés

A feladat először mindig a helyi tükröt frissíti. A fenti SSH-s másolathoz sem `archive` blokk, sem `force` beállítás nem kell. A [távoli mentés példája](examples/remote-backup/README.md) a szükséges mountokat is bemutatja.

- **`compress: true` (alapértelmezés)** esetén a program ellenőrzött tar.gz fájlt tölt fel. A példában a szerveren a 14 legfrissebb archívum marad meg. A program a konténer `/tmp` könyvtárában létrehoz egy privát alkönyvtárat, és ott tömöríti a fájlokat. A másolás végén az ideiglenes könyvtárat a tartalmával együtt törli. Ez sikertelen átvitelkor és szabályos megszakításkor is megtörténik. Közvetlenül Linuxon futtatva a `TMPDIR` szerinti könyvtárat használja, ennek hiányában a `/tmp`-t. Egy teljes archívumra elegendő szabad hely kell, több cél esetén is ugyanazt a fájlt tölti fel.
- **`compress: false`** esetén az rsync SSH-n keresztül, forrásonként másol a tükörből. Megmarad a tükör könyvtárszerkezete, és ugyanazok a kizárási szabályok és metaadat-beállítások érvényesek. Ha például a forrás `/srv/docker`, akkor `preserve_path: false` mellett a fájlokat a távoli gépen a `<célkönyvtár>/docker/` alatt találod. A `retention_count` ilyenkor nem számít. Alapból azok a fájlok is megmaradnak, amelyek csak a távoli gépen vannak meg. **A `sync.delete: true` a távoli gépen is törölhet fájlokat**, az adott forráshoz tartozó alkönyvtáron belül. A dry-run nem csatlakozik SSH-n, ezért ezeket a törléseket nem tudja előre megmutatni. Ha az átvitel félbeszakad, az addigi módosítások és törlések megmaradhatnak.

**Meglévő SSH-s feladat frissítésekor** az eddigi helyi archívumok megmaradnak. Ha továbbra is szeretnél újakat készíteni melléjük, az `archive.enabled: true` mellett az `archive.directory` mezőben is add meg az eddig használt útvonalat. Enélkül az SSH-s feladat akkor sem tárol új archívumot a hoston, ha az alapbeállításokban bekapcsoltad az archiválást. Ha helyben is megőrzöd az archívumot, a program ezt használja fel a tömörített másolatokhoz. SSH-cél nélküli feladatnál továbbra is a `<destination>.archives/<job-name>` az alapértelmezett archívumkönyvtár.

Az archívumba csak a feladathoz tartozó tükrözött fájlok és könyvtárak kerülnek, a tükör elrendezésének megfelelő relatív útvonalon. A fájlnévben szerepel a helyi dátum és idő, a Unix-epoch óta eltelt nanoszekundumok száma és egy véletlen utótag. Ilyen név például a `documents_2026-11-29_03-00-00_1795917600000000000_6ec7d9a21528.tar.gz`.

A program a végleges archívum mellé először privát `.partial` fájlt ír. Ellenőrzi a gzip adatfolyamot és a tar szerkezetét, majd átnevezi a fájlt. A logban és az állapotjelentésben az ideiglenes archívum mérete és az elkészítéséhez szükséges idő is megjelenik.

Helyi másolatnál a végleges átnevezés előtt a program ellenőrzi, hogy egyezik-e a fájl tartalma. Az SSH-kapcsolathoz szigorú hostkulcs-ellenőrzés és nyilvános kulcsú hitelesítés kell, a távoli gépen pedig rsync, Bash és GNU coreutils szükséges. A portot a kapcsolatnál adhatod meg. A régi formátumnál továbbra is használhatsz SSH-aliast. A megadott távoli útvonal abszolút, és csak betűt, számjegyet, pontot, aláhúzást, kötőjelet és perjelet tartalmazhat.

A program a távoli gépen a GNU `df` paranccsal ellenőrzi a szabad helyet és a szabad inode-ok számát. Ha a fájlrendszer nem tudja megbízhatóan megadni a szabad bájtok számát, az átvitel el sem indul. Az archívumot a program ideiglenes néven tölti fel, és a végleges átnevezés előtt összehasonlítja a helyi és a távoli fájl SHA-256-ellenőrzőösszegét. Kapcsolati vagy átviteli hiba esetén a korábban elkészült archívumok megmaradnak. Kényszerített leállításkor, vagy ha takarítás közben elérhetetlenné válik a távoli gép, maradhatnak ideiglenes fájlok, amelyeket utólag megvizsgálhatsz.

Célonként és feladatonként a `retention_count` darab legújabb kész archívum marad meg. Az alapérték mindenhol öt, a nulla az összes kész archívumot megtartja. Egy adott célon akkor töröl a program régi archívumot, ha ugyanott egy új archívum ellenőrzése és a kötelező utóparancsok is sikerültek. Más feladat fájljaihoz, ideiglenes fájlokhoz, szimbolikus linkekhez és az elvárt formátumtól eltérő nevű fájlokhoz nem nyúl. A sorrendet a fájlnévben szereplő Unix-időbélyeg alapján állapítja meg, így a helyi időzóna változása nem borítja fel a sorrendet. A megőrzött archívumok között olyan ellenőrzött elsődleges példány is lehet, amelynek a másolása vagy az utóparancsa később meghiúsult. A tükörben mindig a legutóbb átmásolt fájlok vannak, verzióelőzmények nélkül.

Minden átvitel előtt a program ellenőrzi a mountokat és a szabad helyet. Ha a fájlrendszer jelenti a szabad inode-ok számát, azt is ellenőrzi. A `min_free_space_mb` egysége MiB. Archívum másolásakor a beállított tartalékon felül a teljes kész archívumnak is el kell férnie. Tükrözésnél, közvetlen SSH-s szinkronizálásnál és tömörítésnél a küszöb azt dönti el, hogy a művelet elindulhat-e. Ideiglenes archívumnál a `sync.min_free_space_mb` értéke érvényes. A fájlok mérete, a tömörítési arány, a kvóták vagy a párhuzamos írások miatt futás közben is elfogyhat a hely. A korábbi archívumok helyhiány esetén megmaradnak. Egy másolat hibája a többi másolatot nem akadályozza. Ha az elsődleges műveletek sikerültek, az eredmény ilyenkor részleges.

## Konfigurációs referencia

A konfiguráció egyetlen YAML-dokumentum. Az ellenőrzés hibát jelez, ha hiányzik egy kötelező mező, ismeretlen vagy ismétlődő kulcs szerepel a fájlban, hibás az érték típusa, átfednek az írható útvonalak, vagy nem biztonságos egy forrás és cél párosítása. A feladat- és projektneveknél számít a kis- és nagybetűk közötti különbség.

A táblázatok a beépített alapértékeket mutatják. Ha egy feladatnál kihagysz egy örökölhető mezőt, először a `defaults` alatt megadott érték érvényesül. Teljes példa a [config.example.yaml](config.example.yaml) fájlban.

### Globális beállítások

| Mező | Típus és alapérték | Mikor használd? |
| --- | --- | --- |
| `name` | Szöveg, `backup-everything` | Ez a projektnév jelenik meg a szerkesztőben és az állapotjelentésekben. Ha például a `name: homelab` beállítást használod, az alapértelmezett MQTT topic prefix `/backup/homelab` lesz. |
| `timezone` | Szöveg, a folyamat `TZ` értéke, ennek hiányában `UTC` | Adj meg IANA-időzónát, például `Europe/Budapest`-et, ha azt szeretnéd, hogy a `0 3 * * *` budapesti idő szerint hajnali háromkor fusson. A logok és az állapotjelentések időbélyegei is ezt a zónát használják. Ha kihagyod, a szolgáltatás a `TZ`-t használja, ennek hiányában az UTC-t. |
| `ssh_connections` | Opcionális YAML-objektum | Kapcsolatonként a `host` és a `username` kötelező. A `port` értéke 1–65535 lehet, alapból `22`. Az egyedi név 1–63 ASCII-betűből, számjegyből, aláhúzásból és kötőjelből állhat, és betűvel vagy számjeggyel kezdődjön. |
| `scheduler.parallel_jobs` | Logikai érték, `false` | Akkor állítsd `true`-ra, ha külön indítod a feladatokat, és azok például független lemezeken dolgoznak. Alapbeállításnál megvárják egymást, így kisebb lehet a lemez terhelése. A `--all` és az induláskori futtatás ettől függetlenül sorrendben halad. |
| `logging.directory` | Abszolút útvonal a hoston, alapból nincs megadva | Használj például `/srv/backup-logs` könyvtárat, ha a hoston futó loggyűjtőnek közvetlenül el kell érnie a fájlokat. A könyvtár már létezzen, legyen írható, és különüljön el a mentési adatoktól. Ha kihagyod a mezőt, a futások logjai a `BACKUP_STATE_DIR/logs` alá kerülnek. |
| `logging.retention_days` | Egész szám, 0–36500, alapból `10` | Állítsd `14`-re, ha két hét logjait szeretnéd visszanézni hibakereséshez. A takarítás a fájl korát 24 órás napokban számolja. Az alapérték 10 nap. A `0` kikapcsolja az alkalmazás logjainak takarítását. |
| `logging.level` | Szöveg, `info` | A `debug` megmutatja, ha egy feladat lockra vár. Ha csak a figyelmeztetések és hibák érdekelnek, válaszd a `warn` szintet. Az `error` csak az alkalmazás hibáit mutatja. Az alapértelmezett `info` a szokásos műveletekről is ír. A kis- és nagybetűk nem számítanak. A parancsok kimenete minden szinten bekerül a logba. |
| `defaults` | YAML-objektum, opcionális | A `defaults.sync.min_free_space_mb` értékét állítsd `2048`-ra, ha a feladatoknál közösen 2 GiB tartalékot szeretnél. Az a feladat is ezt örökli, amely csak a `sync.delete` értékét írja felül. A program a beágyazott objektumokat rekurzívan, mezőnként egyesíti. A feladat saját listája teljes egészében felülírja az örökölt listát. Az `exclude: []` például törli az örökölt kizárásokat. Ha a `defaults` hiányzik, minden feladat a beépített értékekből indul ki. |
| `jobs` | Nem üres lista, kötelező | Ha dokumentumokat óránként, a fotókat pedig hetente mentenéd, adj meg két feladatot. Külön célt is beállíthatsz nekik, és külön látszanak a futási előzményeik. A konfigurációhoz legalább egy feladat kell. |

### A feladat és a forrás beállításai

| Mező | Típus és alapérték | Mikor használd? |
| --- | --- | --- |
| `name` | Szöveg, kötelező | A `documents` nevű feladatot a `backup --job documents` paranccsal indíthatod, és ezt a nevet keresd a logokban és az állapotjelentésekben. A név legyen egyedi. 1–63 karakterből állhat, ASCII-betűkből és számjegyekből, valamint aláhúzásból és kötőjelből. Az első karakter betű vagy számjegy legyen. |
| `schedule` | Szöveg, kötelező | A `"0 3 * * *"` naponta 03:00-ra ütemezi a mentést a megadott időzóna szerint. Letiltott feladatnál is adj meg idézőjelbe tett, ötmezős cron kifejezést. |
| `sources` | Nem üres lista, kötelező | A `[/srv/photos, /srv/export.sql]` egy futásban menti a könyvtárat és a külön fájlt. Ha bármelyik megadott forrás hiányzik, a szinkronizálás el sem indul. |
| `sources[].path` | Abszolút útvonal a hoston, a forrást leíró objektumban kötelező | Ha erre a forrásra külön mountellenőrzés kell, adj meg például `path: /mnt/input-drive/reports` értéket, mellé pedig `required_mount` és `sentinel` mezőt. További beállítások nélkül az abszolút útvonalat közvetlenül is beírhatod a listába. |
| `destination` | Abszolút útvonal a hoston, kötelező | Add meg például a `/srv/backup/photos` útvonalat, hogy a fotómentésnek saját írható tükörkönyvtára legyen, a forrásoktól és a többi feladat céljától elkülönítve. |
| `force` | Logikai érték, `false` | A `true` megengedi, hogy az új feladat egy meglévő, írható bind mounton belül létrehozza a hiányzó tükörkönyvtárát. Alapbeállításnál a feladat hibával leáll, ha a tükör gyökere hiányzik. Ha már létezik, a feladat mindkét beállítással létrehozhat benne fájlokat és alkönyvtárakat. |
| `enabled` | Logikai érték, `true` | Amíg előkészíted a mentés célját, állítsd `false`-ra. A feladat a konfigurációban marad. Ilyenkor az ütemező, az induláskori mentés és a `--all` is kihagyja, és kézzel indítva sem fut le. Alapból minden feladat engedélyezett. |
| `preserve_path` | Logikai érték, `true` | Ha elég a forráskönyvtár neve, állítsd `false`-ra. A `/srv/photos` ekkor a `<destination>/photos` könyvtárba kerül. Ennél a beállításnál a források utolsó útvonaleleme egy feladaton belül nem ismétlődhet. Az alapérték megtartja a teljes szerkezetet, így a cél `<destination>/srv/photos` lesz. |
| `run_on_startup` | Logikai érték, `false` | A `true` hasznos, ha az engedélyezett feladatnak már telepítéskor vagy újraindításkor le kell futnia, még az ütemező indulása előtt. Ha kihagyod, a feladat az ütemezett időpontban vagy kézi indításra fut. |
| `exclude` | Szövegek listája, `[]` | A `["/cache/***", "*.tmp"]` kihagyja a gyorsítótárat és az ideiglenes fájlokat. Minden forráskönyvtárban külön érvényesül, így a gyorsítótárra vonatkozó minta a forrás gyökeréhez képest illeszkedik. Fájlként megadott forrásra nincs hatással. Üres listánál nincs kizárás. |
| `pre_commands` | Lista, `[]` | Adj meg például egy `docker exec app export-data` előparancsot, ha a tükrözés előtt friss adatbázis-dump kell. Üres listánál a mentés a forráson már elérhető fájlokkal kezdi a szinkronizálást. [Adatbázis-exportálási példák](examples/databases/README.md) |
| `post_commands` | Lista, `[]` | Ha saját ellenőrzést szeretnél a sikeres tükrözés és elsődleges archiválás után, meghívhatsz például egy `/usr/local/bin/check-backup` scriptet. Ha hibával tér vissza, a futás sikertelen, a program pedig ebben a futásban kihagyja a régi archívumok takarítását. Üres listánál nincs utóparancs. |
| `pre_commands[].command`, `post_commands[].command` | Nem üres szöveg, a parancsot leíró objektumban kötelező | Ha egy exporthoz egyedi időkorlát kell, használj objektumot, például `{command: "docker exec app export-data", timeout_seconds: 900}`. Ha csak a parancs szövegét adod meg, az alapbeállítások érvényesek. A mentési folyamat a saját környezetében adja át a parancsot a `bash -c`-nek. |
| `pre_commands[].timeout_seconds`, `post_commands[].timeout_seconds` | Egész szám, 1–86400, alapból `300` | Ha egy export öt percnél tovább tarthat, adj több időt, például `900` másodpercet. Ez 15 perc. Ha kihagyod, öt perc után lejár az időkorlát. Az időtúllépés parancshibának számít. |
| `pre_commands[].continue_on_error`, `post_commands[].continue_on_error` | Logikai érték, `false` | Opcionális műveletnél, például diagnosztikai adatgyűjtésnél a `true` megengedi a folytatást. Előparancsnál a hiba bekerül a jelentésbe, és a futás eredménye legjobb esetben is `partial`. Utóparancsnál lefuthat a sor többi parancsa, de az egész futás sikertelen. Alapbeállításnál a parancsok sora az első hibánál megáll. |
| `required_mount`, `sentinel` | Opcionális útvonal és YAML-objektum | A feladat szintjén megadva a tükör célját ellenőrzik. Ha a forrás és az archívum külön külső lemezen van, a forrás objektumán és az `archive` alatt külön állítsd be őket. Helyi másolatoknál ugyanezek a mezők használhatók. Részletek a következő táblázatban. |
| `sync`, `archive` | YAML-objektumok, opcionálisak | A `sync` alatt a tükrözést szabályozhatod, az `archive` alatt a korábbi állapotok megőrzését. Kihagyva az örökölt vagy beépített beállítások érvényesek. Az objektumon belüli mezőket egyesével is felülírhatod. |
| `copies` | Lista, `[]` | Helyi archívummásolatot és távoli SSH-célt is megadhatsz. Csak a helyi másolatokhoz kell az `archive.enabled: true`. SSH-célonként választhatsz az átviteli módok közül. |

### Tükrözés, archiválás és másolatok

| Mező | Típus és alapérték | Mikor használd? |
| --- | --- | --- |
| `sync.delete` | Logikai érték, `false` | Ha `true`, a forrásból hiányzó fájlok a tükör és az rsync-kel készülő SSH-s másolat megfelelő alkönyvtárából is törlődnek. Alapból megmaradnak. A `--dry-run` csak a tervezett helyi törléseket mutatja meg. |
| `sync.min_free_space_mb` | Egész szám, 0–1000000000, alapból `1024` | A `2048` érték legalább 2 GiB szabad helyet követel meg a tükör frissítése előtt. Alapból 1024 MiB kell. A `0` kikapcsolja a bájtban mért alsó határt. A szabad inode-okat a program továbbra is ellenőrzi, ha a fájlrendszer megadja a számukat. |
| `sync.hardlinks` | Logikai érték, `false` | Állítsd `true`-ra, ha a forrásban több fájlnév ugyanarra az inode-ra mutat, és a tükörben is hard linkeket szeretnél. Ez egy-egy könyvtár átvitelén belül működik. Alapbeállításnál az rsync külön fájlokként másolhatja őket. |
| `sync.acls` | Logikai érték, `false` | Akkor érdemes `true`-ra állítani, ha például egy megosztott könyvtárban név szerint adtál jogot felhasználóknak vagy csoportoknak. Bekapcsolva az rsync és az archiválás is megőrzi az ACL-eket. Alapbeállításnál az rsync csak a szokásos jogosultsági biteket másolja át. |
| `sync.xattrs` | Logikai érték, `false` | Használd a `true` értéket, ha egy alkalmazás kiterjesztett attribútumokban tárol adatot, például `user.comment` néven. Az rsync és az archiválás egyaránt átveszi ezeket, ha a fájlrendszer és a jogosultságok engedik. Az rsync alapbeállításnál kihagyja a forrás xattr-adatait. |
| `archive.enabled` | Logikai érték, `false` | Kapcsold be, ha helyben is megőriznéd a korábbi verziókat. SSH-cél esetén az `archive.directory` mezőt is töltsd ki hozzá. Az SSH-s másolat tömörítését ettől függetlenül állíthatod be. |
| `archive.directory` | Abszolút útvonal a hoston, opcionális | Válassz írható könyvtárat a tükrön és a forrásokon kívül, például `/srv/archives/photos`. Ha kihagyod, az SSH-s feladat nem tárol helyben archívumot. SSH-cél nélkül az alapértelmezett útvonal `<destination>.archives/<job-name>`. |
| `archive.force` | Logikai érték, `false` | A `true` engedi, hogy a program egy előkészített, írható fájlrendszeren létrehozza a hiányzó archívumkönyvtárat. A mount és a jelzőfájl ellenőrzése továbbra is lefut. Alapbeállításnál a hiányzó könyvtár archiválási hibát okoz. |
| `archive.format` | Szöveg, `tar.gz` | Írd be a `tar.gz` értéket, ha a konfigurációban is fel szeretnéd tüntetni, milyen formátumból lehet visszaállítani. Ez az egyetlen támogatott érték. Kihagyva is gzip-pel tömörített tar archívum készül. |
| `archive.retention_count` | Egész szám, 0–100000, alapból `5` | Napi mentéshez állítsd `7`-re, ha a takarítás után hét kész elsődleges archívumot szeretnél megtartani. Ez darabszám, ezért kimaradó futásoknál hét napnál hosszabb időszakot is lefedhet. Alapból öt archívum marad. A `0` az összeset megtartja. |
| `archive.min_free_space_mb` | Egész szám, 0–1000000000, alapból a feladat szinkronizálási tartaléka | A `4096` érték legalább 4 GiB szabad helyet követel meg az archívum fájlrendszerén, mielőtt elindul a tömörítés. Ha külön nem adod meg, a feladatnál érvényes `sync.min_free_space_mb` érték számít. |
| `copies[].name` | Szöveg, másolatonként kötelező | Az `offsite` névvel megtalálod a távoli másolatot az állapotjelentésben és a hibák között. A feladatnevekre vonatkozó szabályok érvényesek, és a név a feladaton belül legyen egyedi. |
| `copies[].connection` | Szöveg, opcionális | Egy létező SSH-kapcsolat neve. Ilyenkor a `destination` mezőbe csak az abszolút távoli útvonalat írd. |
| `copies[].destination` | Szöveg, másolatonként kötelező | A `/mnt/backup-ssd/photos` lehet egy másik helyi lemez, a `backup@vault:/srv/archives/photos` pedig egy távoli SSH-cél. Minden másolatnak saját célútvonalat adj. |
| `copies[].compress` | Logikai érték, `true`, csak SSH-hoz | Alapból ellenőrzött tar.gz fájl kerül a távoli gépre. Állítsd `false`-ra, ha a tükörből közvetlenül rsync-kel szeretnél másolni. |
| `copies[].force` | Logikai érték, `false` | Ha a helyi lemez már készen áll, de a célkönyvtár még hiányzik, a `true` megengedi a programnak, hogy létrehozza. Alapbeállításnál a hiányzó könyvtár miatt meghiúsul a másolás. SSH-másolatnál hagyd ki a mezőt, és a távoli gépen hozd létre előre a könyvtárat. |
| `copies[].retention_count` | Egész szám, 0–100000, alapból `5` | Célonként ennyi kész archívum marad meg. A `14` a legutóbbi tizennégyet tartja meg, a `0` mindet. Közvetlen rsync-es másoláskor nincs hatása. |
| `copies[].min_free_space_mb` | Egész szám, 0–1000000000, alapból a feladat szinkronizálási tartaléka | A `2048` értékkel minden közvetlen rsync-átvitel előtt legalább 2 GiB szabad hely kell a célon. Archívum másolásakor ezen felül az új archívumnak is el kell férnie. |
| `copies[].connect_timeout_seconds` | Egész szám, 1–300, alapból `10` | Ha az SSH-nak lassú kapcsolaton több időre van szüksége, állíts be például `30` másodpercet. Kihagyva a kapcsolat felépítésére 10 másodperc jut. |
| `copies[].transfer_timeout_seconds` | Egész szám, 1–86400, alapból `3600` | Nagy archívum SSH-s feltöltéséhez megadhatsz `7200` másodpercet, vagyis két órát. Kihagyva egy óra a korlát, külön-külön a feltöltésre, az egyes források rsync-átvitelére, a távoli előzetes ellenőrzésre, az eredmény ellenőrzésére és a megőrzési műveletre. |
| `required_mount` | Abszolút útvonal a hoston, alapból nincs megadva | Add meg például a `/mnt/backup-ssd` útvonalat, ha egy helyi másolatnak az oda csatolt SSD-re kell kerülnie. A program elutasítja a célt, ha a pontos csatolási pont nem látszik. Dockerben jelzőfájl is kell mellé. Ha kihagyod a mezőt, a program továbbra is ellenőrzi, melyik mount alá esik az útvonal. Ha van külön jelzőfájl, a fájlrendszert azzal is azonosíthatja. |
| `sentinel.path`, `sentinel.value` | Abszolút fájlútvonal a hoston és nem üres szöveg, a `sentinel` megadásakor mindkettő kötelező | A `sentinel: {path: /mnt/backup-ssd/.volume-id, value: ssd-01}` alapján a program ellenőrzi, hogy a várt lemezt látja-e. A jelzőfájl normál fájl legyen ugyanazon a mounton, az írható mentési könyvtárakon kívül. A tartalma egyezzen az elvárt értékkel. A végén lehet egy sortörés. Linuxon közvetlenül futtatva a `required_mount` jelzőfájl nélkül is ellenőrizhető. Dockerben a `required_mount` mellé kötelező a `sentinel`. |

Ha egyik mountellenőrzést sem állítod be, a szokásos ellenőrzéseken egy rendszerlemezen lévő könyvtár is átmehet, miközben a külső meghajtó nincs csatlakoztatva.

A helyi adatútvonalak a mountolt könyvtárfán belül abszolútak. Szóköz lehet bennük, `.` és `..` útvonalelem nem. A program normalizálja az ismétlődő és a záró perjeleket. A fájlrendszer gyökerét nem lehet adatútvonalként megadni. A helyi céloknak már létezniük kell, kivéve, ha saját beállításuk engedi a létrehozásukat. A forrásfájloknak és -könyvtáraknak a szinkronizálás előtt létezniük kell. Az írható gyökérkönyvtárak letiltott feladatoknál sem fedhetik át egymást. Több feladat használhatja ugyanazt a forrást, ha egyik sem ír rá.

### MQTT-beállítások

| Mező | Típus és alapérték | Mikor használd? |
| --- | --- | --- |
| `mqtt.enabled` | Logikai érték, `false` | Állítsd `true`-ra, ha az állapotot például a Home Assistantban szeretnéd látni. Alapból a program helyben rögzíti az állapotot, MQTT-üzenetet nem küld. |
| `mqtt.host` | Szöveg, bekapcsolt MQTT-nél kötelező | Add meg a broker DNS-nevét, például `mqtt.example.net`, vagy az IP-címét. A jelentések erre a brokerre érkeznek. Kikapcsolt MQTT-nél a mezőt kihagyhatod. |
| `mqtt.port` | Egész szám, 1–65535, alapból `1883`, TLS-nél `8883` | Ha a helyi broker más porton figyel, add meg például a `2883` értéket. Kihagyva titkosítatlan kapcsolathoz 1883-at, TLS-hez 8883-at használ a program. A 8883-as porthoz `mqtt.tls.enabled: true` szükséges. |
| `mqtt.topic` | Szöveg, `/backup/<name>` | A prefix (például `backup/homelab`) nem lehet üres, nem tartalmazhat MQTT-helyettesítő karaktereket, és nem végződhet perjellel. Ha a `name` és az `mqtt.topic` mezőt is kihagyod, a prefix továbbra is `/backup/docker-backup`, így a meglévő feliratkozásokat nem kell módosítanod. |
| `mqtt.retain` | Logikai érték, `true` | Hagyd bekapcsolva, ha újracsatlakozáskor rögtön látni szeretnéd a feladatok és az összesítés utoljára közzétett állapotát. Ha csak az élő frissítések érdekelnek, állítsd `false`-ra. Az új üzenetek ekkor retained jelölés nélkül érkeznek. A régebbi retained üzenetek a brokernél megmaradnak. |
| `mqtt.qos` | Egész szám, 0–2, alapból `1` | Az `1` legalább egyszeri kézbesítést kér, így egy jelentés ismétlődhet. Egy tesztfelülethez elég lehet a `0`, ha egy-egy kimaradó frissítés belefér. A `2` ezen az MQTT-kapcsolaton pontosan egyszeri kézbesítést kér, több protokollüzenet árán. |
| `mqtt.username_env`, `mqtt.password_env` | Környezeti változók nevei, alapból nincsenek megadva | Ha a folyamat a környezetéből kapja a hitelesítő adatokat, adj meg például `BACKUP_MQTT_USERNAME` és `BACKUP_MQTT_PASSWORD` változónevet. A kliens csak azt a hitelesítő adatot küldi el, amelyhez megadtál egy változót vagy fájlt. Ha jelszót adsz meg, felhasználónév is kell. |
| `mqtt.username_file`, `mqtt.password_file` | Abszolút útvonalak a hoston, alapból nincsenek megadva | Ha a hitelesítő adatokat privát, egysoros fájlokként mountolod, használhatod például a `/srv/backupeverything/secrets/mqtt-user` és a `/srv/backupeverything/secrets/mqtt-password` útvonalat. Adatonként legfeljebb egy forrást adj meg. Ha sem fájlt, sem változót nem adsz meg egy adathoz, a kliens azt nem küldi el. |
| `mqtt.timeout_seconds` | Egész szám, 1–60, alapból `5` | Ha a broker lassan nyugtázza az üzeneteket, beállíthatsz `10` másodpercet. Kihagyva egy normál küldési kísérletre öt másodperc jut. Az ismételt indításról szóló eseményeknél legfeljebb két másodperc a korlát. |
| `mqtt.attempts` | Egész szám, 1–5, alapból `2` | Akadozó hálózaton adj meg `3` próbálkozást a rendes állapotjelentésekhez. Alapból jelentésenként kétszer próbálkozik a program. Ismételt indításról szóló eseményt egyszer próbál elküldeni. |
| `mqtt.tls.enabled` | Logikai érték, `false` | TLS-es brokernél állítsd `true`-ra, hogy titkosítva menjenek a jelentések és a hitelesítő adatok. A TLS a broker azonosságát is ellenőrzi. Az alapértelmezett `false` titkosítatlan kapcsolatot használ. |
| `mqtt.tls.ca_file` | Abszolút útvonal a hoston, alapból nincs megadva | Ha a broker tanúsítványát privát CA adta ki, adj meg egy PEM-csomagot, például `/srv/backupeverything/secrets/broker-ca.pem` útvonalon. Ehhez TLS kell. Kihagyva a kliens a rendszer megbízható tanúsítványait használja. |

### Környezeti változók

| Változó | Alapérték | Mikor használd? |
| --- | --- | --- |
| `HOST_ROOT` | `/host` | Linuxon közvetlen futtatáshoz add meg a `HOST_ROOT=''` értéket. Ezzel a YAML-beli `/srv/photos` a hoston is `/srv/photos`. Alapbeállításnál a program ugyanezt az útvonalat a `/host` alatt keresi. |
| `BACKUP_HOST_ROOT` | `/` | Ha csak a `/mnt` alatt lévő könyvtárakra van szükség, a Compose `.env` fájljában add meg a `BACKUP_HOST_ROOT=/mnt` értéket. A könyvtárnak már léteznie kell. A YAML-beli `/srv/photos` ilyenkor a hoston a `/mnt/srv/photos`. Kihagyva a Compose a host teljes `/` könyvtárát átadja a konténernek. |
| `BACKUP_CONFIG_DIR` | `.` | A hoston már létező könyvtár a `config.yaml` és a szerkesztő által készített biztonsági másolatok számára. A gyökérkönyvtárban lévő és a kész image-hez tartozó Compose-fájlban használható. |
| `BACKUP_IMAGE` | `ghcr.io/redakker/backupeverything:latest-legacy` | A kész image-et használó Compose-fájlhoz a `.env`-ben add meg, ha egy másik közzétett taget vagy digestet szeretnél használni. |
| `BACKUP_CONFIG` | `/app/config.yaml` | Ha közvetlenül Linuxon futtatsz, és a konfiguráció a repository gyökérkönyvtárában van, használd a `BACKUP_CONFIG="$PWD/config.yaml"` értéket. Az alapérték a konténerben használt útvonal. A parancssori `--config` minden esetben felülírja. |
| `BACKUP_STATE_DIR` | `/app/state` | Közvetlen Linux-futtatásnál a `BACKUP_STATE_DIR="$HOME/.local/state/backupeverything/state"` a mentést futtató felhasználó saját könyvtárába teszi a lockfájlokat, a jelentéseket és alapbeállításnál a logokat. A könyvtár tulajdonosa a mentést futtató felhasználó legyen. A Compose az alapértelmezett útvonalra mountolja az állapotot tároló named volume-ot. |
| `BACKUP_RUN_DIR` | `/app/run` | Közvetlen Linux-futtatásnál megadhatod a `BACKUP_RUN_DIR="$HOME/.local/state/backupeverything/run"` értéket. Ebben a privát, írható könyvtárban tartja az ütemező a konfiguráció snapshotját, a crontabot, a PID-et és a saját lockját. A `BACKUP_STATE_DIR`-től eltérő könyvtárat adj meg. A szolgáltatás alapból az `/app/run` útvonalon tartja ezeket. |
| `TZ` | `UTC`, ha hiányzik | Add meg a folyamat környezetében például a `TZ=Europe/Budapest` beállítást. Ha a YAML-ban beállítod a `timezone` értékét, az elsőbbséget élvez. Ha egyik sincs megadva, az ütemezés és az időbélyegek UTC-t használnak. |
| Az `mqtt.*_env` mezőkben megadott változók | Alapból nincsenek megadva | Ha a YAML hivatkozik rájuk, adj nekik egysoros értéket. Ilyen változó lehet a `BACKUP_MQTT_USERNAME` és a `BACKUP_MQTT_PASSWORD`. Ha egy hivatkozott változó hiányzik vagy üres, az MQTT-küldés meghiúsul. |

Az elő- és utóparancsok öröklik a folyamat környezetét. Csak azokat a változókat add át, amelyek a szolgáltatásnak vagy a parancsoknak kellenek.

## Parancssori használat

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

A kapcsolók leírását a `backup --help` mutatja, a verziót a `backup --version` írja ki. A `--validate` a YAML-t és az összes ütemezést ellenőrzi. A mountokat, a források és célok tényleges elérhetőségét, valamint a szabad helyet a program a mentés vagy a dry-run során vizsgálja.

Ha fut a szolgáltatás, a kézi mentést és a listázást is `docker compose exec`-kel indítsd, hogy a szolgáltatás ellenőrzött konfigurációs snapshotját használd. Ha az ütemező áll, a `docker compose run --rm` friss konténert indít, és az aktuális konfigurációs fájlt tölti be. A `--all` az engedélyezett feladatokat sorrendben futtatja, és egy hiba után is folytatja a többivel.

| Kilépési kód | Jelentés |
| --- | --- |
| 0 | Minden megkísérelt művelet sikerült, vagy `--all` futásnál nincs engedélyezett feladat. |
| 1 | Egy kötelező művelet meghiúsult. |
| 2 | Hibás a konfiguráció, valamelyik argumentum, függőség vagy futtatási beállítás. |
| 3 | Az elsődleges mentés elkészült, de egy előparancs hibája után folytatódott, vagy másolási, illetve megőrzési hiba történt. |
| 4 | A kézi indítás kimaradt, mert a feladat le van tiltva, már fut, vagy futásra vár. |
| 130 / 143 | Közvetlen megszakítás SIGINT / SIGTERM jelzéssel. |

Ha a `--all` többféle hibával zárul, a kilépési kódok csökkenő prioritása 1, 2, 3 és 4. Ha ugyanaz az ütemezett feladat már fut vagy várakozik, a program logolja a kihagyott indítást, és 0-val lép ki, így az ütemező ezt nem jelzi hibának.

A dry-run ellenőrzi az útvonalakat, és megmutatja a ténylegesen érvényes konfigurációt a kényes értékek kitakarásával. Ha a cél szülőkönyvtára létezik, az rsync saját dry-run módjával tételesen kilistázza a változásokat. A kimenetben látszanak a tervezett archívumok, a másolati célok és a helyi megőrzési szabály alapján törlésre jelölt fájlok is.

Dry-runban kimaradnak az elő- és utóparancsok, az MQTT-küldés, a rendes futási log és az állapotfrissítés. Ha hiányzik a cél szülőkönyvtára, vagy a forrást egy kihagyott előparancs hozná létre, a becslés hiányos lehet. A távoli ellenőrzést és takarítást a program a tényleges futásra hagyja. A dry-run végrehajtási lock nélkül fut, így közben egy valódi mentés módosíthatja a vizsgált tükröt.

Ha a repositoryból építed az image-et, a forrás frissítése után futtasd a `docker compose up -d --build` parancsot. Ha kész image-et használsz, kövesd a [frissítési lépéseket](#telepítés-kész-image-ből). A szolgáltatás induláskor ellenőrzi a konfigurációt. A futás eredményét és a hibákat a fenti kézi parancsokkal nézheted meg.

A konténer újralétrehozásakor tartsd meg a Compose-projektet, az állapotot tároló named volume-ot és a host bind mountjait. A `docker compose down` megtartja a volume-ot. A `-v` kapcsolóval a volume és vele a futási előzmények is törlődnek. A hostról mountolt könyvtárakban tárolt mentések és logok a konténer eltávolítása vagy újralétrehozása után is megmaradnak.

## Logok és konténerállapot

Minden futáshoz külön, privát `<job>_<run-id>.log` készül. Alapbeállításnál a fájl a `BACKUP_STATE_DIR/logs` alá kerül. Ha megadtad a `logging.directory` mezőt, a program az ott megadott, meglévő könyvtárba ír. Az eseményeket és a parancsok kimenetét a konténer logging driverének is elküldi. A logban szerepel a helyi idő az UTC-eltolással, az üzenet súlyossága, a feladat és a művelet, hiba esetén pedig szükség szerint a hibakód.

A program a mentésektől függetlenül, minden éjfélkor takarítja a régi futási logokat. A fájl módosítási idejét veszi alapul. Az aktív, lockolt logokat, a szimbolikus linkeket és a saját fájlnévformátumától eltérő fájlokat kihagyja. A Compose az alkalmazástól függetlenül forgatja a saját JSON-logjait 10 MB-os mérethatárral, legfeljebb három fájlt tartva meg.

A healthcheck az ütemező folyamatát, az ellenőrzött konfigurációs snapshotot, a crontabot és az állapotkönyvtárakat vizsgálja. A konténer állapotát a `docker compose ps`, a mentések eredményét a `docker compose exec backup backup --list-jobs` paranccsal nézd meg. Egy sikertelen mentés mellett az ütemező továbbra is működhet, és a healthcheck sikeres maradhat.

## Tartós statisztika

A Compose a saját YAML-fájlja mellett létrehozza a `./data` könyvtárat, és írhatóan csatolja a konténerbe a `/data` útvonalon. A hoston csak ez a könyvtár jön létre automatikusan. Minden példánynak adj külön könyvtárat a mentési útvonalakon kívül, és korlátozd a hozzáférést. Ha közvetlenül a Dockert indítod, add meg a `-v "$PWD/data:/data"` kapcsolót. Natív Linuxon, üres `HOST_ROOT` mellett a program a `BACKUP_STATE_DIR/data` könyvtárat használja.

- A `data/statistics.json` feladatonként tárolja az UTC-időbélyegeket, a számlálókat és a legutóbbi futás eredményét. Ehhez MQTT sem kell. A fájlt az ütemező induláskor létrehozza, de egy kézzel indított mentés is létre tudja hozni. A kihagyott futások és a dry-run nem módosítják. A részleges és a megszakadt mentés hibának számít. Átnevezéskor a feladat új számlálókat kap.
- Az egyidejű írásokat a `data/statistics.lock` hangolja össze. Ha a program nem tudja menteni a statisztikát, ellenőrizd a jogosultságokat és a szabad helyet. A mentés eredménye ettől nem változik. Hibás JSON vagy eltérő séma esetén a régi fájl megmarad `statistics.json.old`, majd `statistics.json.1.old` stb. néven. Ez korábbi verzióra visszaálláskor is így működik. A program ezeket a fájlokat nem alakítja át, és nem törli.
- A feladatok állapotjelentései, a futást szabályozó lockok és alapbeállításnál a logok továbbra is a named volume-on maradnak. A számlálókat a telepítési könyvtárból nullázhatod.

```bash
docker compose stop
rm -f ./data/statistics.json
docker compose up -d
```

Induláskor új fájl készül. Ha leállítás után a teljes könyvtárat törlöd, a félretett statisztikákat, a mentési határidőket és a régi retained MQTT-üzenetek törléséhez szükséges topiclistát is elveszíted. Előtte nézd át a [monitorozási útmutatót](README.homeassistant.hu.md).

## MQTT-monitorozás

Olyan MQTT brokert használj, amelyet a konténer már elér. A következő mezőket a meglévő mentési konfigurációhoz add hozzá.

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

A hitelesítő adatokat a Compose-példa privát `.env` fájljában add meg, vagy mountolj egysoros fájlokat, és állítsd be a megfelelő `*_file` mezőket. A brokernél adj közzétételi jogot a felhasználónak a választott topic prefixre. Ha a `ca_file` nincs megadva, a TLS a Docker image gyökértanúsítványai alapján ellenőrzi a broker tanúsítványát. TLS-nél az alapértelmezett port 8883, szükség esetén külön is megadhatod. A szolgáltatás ideiglenes, privát Mosquitto-klienskonfigurációt készít, hogy a hitelesítő adatok ne szerepeljenek a küldést végző parancs argumentumai között.

| Topic | Mit kapsz rajta? |
| --- | --- |
| `backup/demo/jobs/documents` | A dokumentummentés legutóbbi állapota, futás közben vagy a végén. |
| `backup/demo/status` | Az összes engedélyezett feladatról szóló legfrissebb ismert jelentés összesítése. |
| `backup/demo/events/documents` | Ismételt indításnál küldött `skipped` esemény retained jelölés nélkül. |

Ha a külső meghajtó nem érhető el, de az elsődleges mentés elkészült, a program például ilyen jelentést küldhet a részleges futásról.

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
    {"code": "MOUNT_NOT_AVAILABLE", "stage": "copies/external", "message": "MOUNT_NOT_AVAILABLE"}
  ],
  "copies": [{"name": "external", "status": "failed"}]
}
```

- `running` jelenik meg, miután a program megszerezte a lockokat és megnyitotta a futás logját.
- `success` jelzi, hogy minden kötelező művelet sikerült.
- `partial` jelzi, hogy az elsődleges mentés sikerült, de a futás egy előparancs hibája után folytatódott, vagy hiba történt másoláskor vagy a megőrzési szabály alkalmazásakor.
- `failed` jelzi, hogy egy kötelező művelet meghiúsult.
- `skipped` ismételt indítás esetén az eseménytopicra kerül. A feladat retained állapota ettől nem változik. Egy letiltott feladat közvetlen indítását a parancssor kihagyásként jelzi.

A másolatoknál a lehetséges állapotok `success`, `failed` és `retention_failed`. A hiányzó mérőszám értéke JSON `null`. A szabad helyet mutató értéket a program az elsődleges fájlrendszeren méri az előzetes ellenőrzéskor. Az archiválás időtartamába az előkészítés és az ellenőrzés is beleszámít. A `last_success_at` csak teljes siker után frissül.

Az összesített állapot `running`, amíg bármelyik feladat fut. Ha egyik sem fut, de valamelyik legutóbbi futása meghiúsult, az eredmény `failed`. Ha ilyen nincs, de van részleges futás, akkor `partial`. Az összesítés akkor `success`, ha minden engedélyezett feladat sikeres. A többi esetben `pending`. Ha egy feladathoz még nincs futási rekord, `never_run` állapotban jelenik meg.

A szolgáltatás az állapotot és az utolsó sikeres futás időpontját az állapot számára fenntartott volume-on tárolja. Ha a broker nem volt elérhető, vagy a konténer futása megszakadt, a jelentés régebbi állapotot mutathat. A szolgáltatás rövid életű MQTT-kapcsolatokat nyit. Last Willt nem állít be. Az elérhetőséget az opcionális heartbeat alapján ellenőrizheted.

A retained üzeneteket megfelelő jogosultsággal a `mosquitto_sub` paranccsal nézheted meg. A példa a 2.0-s vagy újabb Mosquitto-kliens szokásos konfigurációs helyére tesz egy privát beállítási fájlt.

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

Titkosítatlan tesztbrokernél használd az 1883-as portot, és hagyd el a CA-kapcsolót. Ha egy üzenetet nem sikerül elküldeni, a program korlátozott számban újrapróbálkozik, és figyelmeztetést ír a logba. A fájlműveletek és az állapotfrissítések folytatódnak.

A feladatok MQTT-jelentéseiben a következő hibakódok szerepelhetnek.

- Forrás, cél, mount vagy szabad hely ellenőrzésekor `SOURCE_NOT_FOUND`, `SOURCE_NOT_MOUNTED`, `DESTINATION_NOT_WRITABLE`, `DESTINATION_NOT_MOUNTED`, `MOUNT_NOT_AVAILABLE`, `INSUFFICIENT_SPACE`.
- Parancsok futtatásakor és tükrözéskor `PRE_COMMAND_FAILED`, `POST_COMMAND_FAILED`, `COMMAND_TIMEOUT`, `RSYNC_FAILED`.
- Archiváláskor, másoláskor vagy takarításkor `ARCHIVE_FAILED`, `ARCHIVE_VERIFICATION_FAILED`, `COPY_FAILED`, `REMOTE_UNREACHABLE`, `RETENTION_FAILED`.
- Megszakítás vagy belső hiba esetén `JOB_INTERRUPTED`, `INTERNAL_ERROR`.

Az ismételt indítás eseményének kódja `JOB_ALREADY_RUNNING`. Ha már az indulási konfiguráció érvénytelen, a program a `CONFIG_INVALID` kódot a standard hibakimenetre írja, mert ekkor még nincs megbízható MQTT-konfiguráció.

## Home Assistant

Az automatikus beállítást, a dashboardokat és az értesítéseket a [Discovery útmutatóban](README.homeassistant.hu.md) találod. A szerkesztőben válaszd a **4. MQTT settings** menüpontot. Ha az MQTT már működik, állítsd a `mqtt.monitoring.enabled` értékét `true`-ra. A `mqtt.monitoring.instance_id` legyen egyedi, tartós azonosító. A feladatnevekre vonatkozó szabályokat kövesd. Az ütemező a `backupeverything/v1/<instance_id>` alá küldi az állapotot. A heartbeat gyakoriságát a `mqtt.monitoring.heartbeat_interval` adja meg másodpercben (10–3600, alapérték 60). A `mqtt.homeassistant.enabled: true` beállítással az entitások automatikusan megjelennek a Home Assistantban. A `mqtt.homeassistant.discovery_prefix` alapértéke `homeassistant`. Alapból mindkét funkció ki van kapcsolva. A hibás opcionális beállításokról figyelmeztetést kapsz. A korábbi értesítési topicok megmaradnak, a részletes hibaüzenetek helyén csak a hibakód megy át.

### Kézi beállítás

Kapcsold a Home Assistant MQTT-integrációját ugyanahhoz a brokerhez. A [példában szereplő szenzorokat és automatizálásokat](examples/home-assistant/home-assistant.yaml) a [telepítési példa](examples/home-assistant/README.md) szerint illeszd be. Ha külön fájlban tartod az automatizálásokat, a lista bejegyzéseit abba tedd. A topicokat igazítsd a projekt `mqtt.topic` értékéhez, az entitásazonosítókat pedig a **Developer Tools → States** (Fejlesztői eszközök → Állapotok) nézetben ellenőrizd. [Home Assistant MQTT-beállítás](https://www.home-assistant.io/integrations/mqtt/) · [MQTT-szenzorok](https://www.home-assistant.io/integrations/sensor.mqtt/)

A példa megmutatja a feladat állapotát, az utolsó sikeres és a legutóbbi futás időpontját, a futás hosszát, az archívum méretét, a szabad helyet, a hibákat és az összesített állapotot. Sikertelen vagy részleges mentéskor értesít, a helyhiányra, a mountproblémára és az SSH-hibára külön szöveget használ. Egy napi mentésnél külön ellenőrzés figyelmeztet, ha 26 órája nem volt teljes siker. Ezt a határt igazítsd az ütemezéshez és ahhoz, hogy mennyi időd van hiba esetén helyreállítani a szolgáltatást. Ha több feladatot figyelnél, vedd fel hozzájuk a megfelelő szenzorokat és automatizálásokat is. [Home Assistant MQTT-trigger adatai](https://www.home-assistant.io/docs/automation/trigger-data/)

## Visszaállítás mentésből

Először külön könyvtárba állíts vissza, és ott hasonlítsd össze az adatokat és a jogosultságokat. Az ellenőrzés után dönts arról, mikor kerülhetnek vissza az éles helyükre. Ha rögtön az éles útvonalra állítasz vissza, meglévő fájlokat írhatsz felül. Az adatok cseréje előtt szükség szerint állítsd le az alkalmazást vagy függeszd fel az írásait. Az ellenőrzéshez csak a szükséges jogosultságokat használd. A végleges visszaállítást a megfelelő felhasználóval és fájlrendszer-jogosultságokkal végezd.

### Visszaállítás a tükörből

Az alábbi parancsokkal a gyorsindítás mintaadataiból először egy fájlt, majd egy teljes könyvtárat állíthatsz vissza.

```bash
restore_dir=$(mktemp -d)
mirror="$PWD/demo-host/srv/backupeverything/backups/documents/srv/backupeverything/source"
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cp --preserve=timestamps -- "$mirror/hello.txt" "$restore_dir/file/"
sudo rsync -a --numeric-ids -- "$mirror/" "$restore_dir/tree/"
sudo cmp -- "$restore_dir/file/hello.txt" "$restore_dir/tree/hello.txt"
```

Rövidített elrendezésnél az egyetlen forráskönyvtár a `<destination>/<basename>` alatt található. Éles visszaállításkor add meg a megfelelő rsync-kapcsolókat az ACL-ekhez, a kiterjesztett attribútumokhoz és a hard linkekhez, ha a mentés megőrizte ezeket.

Ha tömörítés nélkül mentettél SSH-n keresztül, rsync-kel másold vissza a kiválasztott fájlt vagy könyvtárat egy üres könyvtárba. A relatív útvonal ugyanaz, mint a helyi tükörben. Hagyd bekapcsolva a szigorú SSH-hostkulcs-ellenőrzést.

### Visszaállítás helyi vagy távoli archívumból

Listázd az archívumokat, és válaszd ki, melyikből szeretnél visszaállítani. A `remote-backup` példa könyvtárából Bashben futtasd az alábbiakat. A felhasználót, a címet és a portot igazítsd az `offsite` kapcsolathoz. A kérdésre az első parancs által kiírt teljes útvonalat add meg.

```bash
remote=backupuser@backup.example.com
opts=(-F /dev/null -i /data/ssh/offsite/id_ed25519 -o Port=22 -o BatchMode=yes
      -o IdentitiesOnly=yes -o IdentityAgent=none -o StrictHostKeyChecking=yes
      -o GlobalKnownHostsFile=/dev/null -o UserKnownHostsFile=/data/ssh/offsite/known_hosts)
docker compose run --rm backup ssh "${opts[@]}" "$remote" 'find /srv/backupeverything/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
read -r -p 'Remote archive path: ' remote_archive
remote_restore=$(mktemp -d)
docker compose run --rm -T -v "$remote_restore:/restore" backup \
  scp "${opts[@]}" "$remote:$remote_archive" /restore/
printf 'Downloaded archive: %s/%s\n' "$remote_restore" "${remote_archive##*/}"
```

A helyi és a letöltött archívumhoz ugyanazokat a parancsokat használhatod. Ha egyetlen elemet bontasz ki, a listában szereplő relatív útvonalat add meg pontosan, kezdő perjel nélkül. A második kicsomagolás külön könyvtárba állítja vissza a teljes archívumot a benne tárolt relatív szerkezettel.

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

A visszaállításhoz használj privát, üres könyvtárat. Mielőtt megnyitod a kibontott fájlokat, ellenőrizd a szimbolikus linkeket. A fenti ellenőrzések a tömörítés épségét és a tar szerkezetét vizsgálják. Ha tudod, vesd össze a fájlokat egy független forrásból származó, ismert ellenőrzőösszeggel, vagy próbáld ki a visszaállítást az alkalmazásban. A tulajdonos és az ACL-ek visszaállításához megfelelő jogosultság és ezeket támogató fájlrendszer kell.

### Visszaállítás SQL dumpból

Válassz kompatibilis adatbázis-verziót és egy üres vagy eldobható célt. Importáláskor lefutnak a dump SQL-utasításai, így meglévő objektumokat és adatokat is felülírhatnak. Ez különösen fontos, ha a dump az összes adatbázist tartalmazza.

MariaDB-hez vagy MySQL-hez készíts megfelelő jogosultságú, privát klienskonfigurációs fájlt a visszaállítási konténer `/run/secrets/restore.cnf` útvonalán. PostgreSQL-hez legyen meg a céladatbázis, valamint minden hivatkozott szerepkör, bővítmény és táblatér. A hitelesítést a visszaállítási környezetben állítsd be, így nem kell jelszót írnod a parancsba. Válaszd ki a dumpot, majd futtasd az adatbázisodhoz tartozó parancsot.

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

SQLite-nál új fájlba állítsd vissza az adatbázist.

```bash
read -r -p 'Restored SQLite backup.sql path: ' dump
restore_dir=$(mktemp -d)
sqlite3 -batch -bail "$restore_dir/application.db" < "$dump"
sqlite3 "$restore_dir/application.db" 'PRAGMA integrity_check;'
```

A visszaállított környezetben ellenőrizd a táblákat, a rekordszámokat és az alkalmazás működését. Akkor derül ki, hogy a dump valóban használható-e, ha az alkalmazást is kipróbálod a visszaállított adatokkal.

## Hibaelhárítás

Először nézd meg a konténert, a friss logokat és a mentési feladatok állapotát a `docker compose ps`, a `docker compose logs --tail=100 backup` és a `docker compose exec backup backup --list-jobs` paranccsal. Ha a szolgáltatás áll, a konfigurációt a `docker compose run --rm backup backup --validate` paranccsal ellenőrizd.

| Tünet vagy hibakód | Mit ellenőrizz? |
| --- | --- |
| A konténer nem indul | Nézd meg a `docker compose up` kimenetét. Ellenőrizd, hogy létezik a `config.yaml` és a `BACKUP_HOST_ROOT`-tal kiválasztott könyvtár. Ha külön bind mountokat használsz, mindegyik hostoldali útvonalát nézd át. A `CONFIG_INVALID` okát a `docker compose logs backup` és szükség esetén a `backup --validate` mutatja meg. |
| Hibás az ütemezés vagy hiányzik a feladat | A `--list-jobs` kimenetében ellenőrizd a `schedule` értékét és azt, hogy engedélyezett-e a feladat. A cron kifejezés öt mezőből álljon, és a YAML-ban idézőjelek közé kerüljön. Nézd meg az időzónát, ellenőrizd a konfigurációt, majd indítsd újra a szolgáltatást. Az aktív crontab a `/app/run/crontab` útvonalon van. |
| `SOURCE_NOT_FOUND` | Az `ls -ld` paranccsal ellenőrizd a forrás eredeti útvonalát, és nézd meg a neki megfelelő helyet a konténerben is. Például futtasd a `docker compose exec backup ls -ld /host/srv/photos` parancsot. Ha előparancs készíti a dumpot, nézd meg a kimenetét és a kilépési kódját. |
| `DESTINATION_NOT_FOUND` | Hozd létre a célkönyvtárat a hozzá tartozó hostoldali útvonalon, vagy állítsd be a `force: true` értéket ennél a helyi célnál. Ha külön logkönyvtárat adtál meg, azt előre hozd létre. |
| `SOURCE_NOT_MOUNTED` vagy `DESTINATION_NOT_MOUNTED` | A logban szereplő útvonalon nézd meg, melyik mount látszik, például a `docker compose exec backup findmnt -T /host/srv/photos` paranccsal. Ellenőrizd a bind mountok konténeroldali célját, a `HOST_ROOT` értékét és a szimbolikus linkeket. A javítás után hozd létre újra a konténert. |
| `DESTINATION_NOT_WRITABLE` | A hoston nézd meg a `findmnt` kimenetében a mount beállításait, a futtató felhasználó azonosítóját és a könyvtár tulajdonosát. A tükörben az útvonal típusának is egyeznie kell a forráséval. Újrapróbálkozás előtt készíts elő megfelelő, írható célt. |
| `MOUNT_NOT_AVAILABLE` | A hoston futtasd a `findmnt --mountpoint /mnt/backup-ssd` parancsot. Ellenőrizd a jelzőfájl tartalmát és azt, hogy a konténer a várt mountot látja-e. Újracsatolás után hozd létre újra a konténert. Beágyazott mount esetén adj meg szűkebb, átfedésmentes útvonalakat. |
| `INSUFFICIENT_SPACE` | A célon futtasd a `df -h` és a `df -i` parancsot. Szabadíts fel helyet, válassz nagyobb fájlrendszert, vagy állítsd át a tartalékot, ha kisebb kerettel is működhet a mentés. A korábbi archívumok megmaradnak. |
| `RSYNC_FAILED` | A feladat logjában keresd az átvitel kilépési kódját és a részletes kimenetet. Nézd meg a jogosultságokat, a fájlrendszer támogatott funkcióit és a forrás futás közbeni változásait. A 23-as vagy 24-es kód okát derítsd ki, majd futtasd újra a mentést. |
| A várttól eltérő könyvtárszerkezet | Vesd össze a `sources`, `destination` és `preserve_path` értékeit [a tükör elrendezésével](#könyvtárszerkezet-és-kizárások). A régi fájlok törlése előtt nézd át a dry-run kimenetét, és ellenőrizd az új szerkezetet. |
| `ARCHIVE_FAILED` vagy `ARCHIVE_VERIFICATION_FAILED` | Nézd meg a GNU tar vagy a gzip kimenetét, a szabad helyet és az archívumkönyvtárat. A meglévő kész archívumokat a `gzip -t` és a `tar -tzf` paranccsal ellenőrizheted. |
| SSH-hitelesítési vagy hostkulcshiba | Próbáld ki az [SSH-kapcsolatot](#ssh-kapcsolatok) a szerkesztőben. Nézd meg, hogy a kulcs a mentésre kijelölt felhasználóhoz tartozik-e, a privát kulcs jogosultsága 0600-e, és az ellenőrzött hostkulcs egyezik-e a szerver kulcsával. |
| `REMOTE_UNREACHABLE` vagy `COPY_FAILED` | Ellenőrizd a DNS-t, a portot, a tűzfalat, a távoli függőségeket, a jogosultságokat és a szabad helyet. A logban keresd a 255-ös SSH-kódot, az időtúllépést, illetve az átvitel és az ellenőrzés kimenetét. A helyi tükör megmarad. Ha ideiglenes archívum készül, a `/tmp` szabad helyét is ellenőrizd. |
| Hibás vagy túl sokáig fut az adatbázis-parancs | Futtasd ugyanazt a parancsot az alkalmazás konténerében. Ellenőrizd a hitelesítő adatokat, a cél jogosultságait, a parancs elérhetőségét és az időkorlátot. Nézd meg azt is, hogy az előző dump használható-e. |
| A Docker socket nem érhető el | Ha valamelyik elő- vagy utóparancs a Dockert használja, nézd meg a `docker compose exec backup docker version` kimenetét. Ellenőrizd az opcionális socket mountot és a felhasználó hozzáférését. A csak fájlokat kezelő feladatoknak a szokásos fájlrendszer-jogosultságok elegendők. |
| MQTT-hitelesítési vagy brokerhiba | Iratkozz fel egy tesztfiókkal ugyanarról a hálózatról. Ellenőrizd a broker címét, a CA-t, a felhasználónevet, a hitelesítő adatok forrását, a topic ACL-jét és a portot. A sikertelen küldés figyelmeztetésként látszik a feladat logjában. |
| Hiányzik vagy régi értéket mutat a Home Assistant-szenzor | A Fejlesztői eszközökben ellenőrizd az entitásazonosítókat, és iratkozz fel a teljes topicra. Nézd meg az MQTT-integráció beállításait, a topic prefixet, a broker retained üzeneteit és a feladat utolsó sikeres futásának időpontját. |
| `JOB_ALREADY_RUNNING` | Nézd meg az előző futás logját, és várd meg a futó vagy sorban álló példányt. A lockok akkor szabadulnak fel, ha a hozzájuk tartozó folyamatok kiléptek. Amíg valamelyik példány aktív lehet, ne töröld a lockfájlokat. |
| A régi archívumok megmaradnak | Nézd meg, hogy készült-e új, ellenőrzött archívum az érintett célra, sikerültek-e az utóparancsok, pozitív-e a megtartandó archívumok száma, és illeszkednek-e a fájlnevek a feladat formátumához. Ellenőrizd a törlési jogosultságot és keresd a `RETENTION_FAILED` hibát. |
| A régi logok megmaradnak | Nézd meg a `logging.retention_days` értékét, a napi takarítás ütemezését, a log mountjának írhatóságát és a fájlok módosítási idejét. Az aktív logok és az idegen fájlok a helyükön maradnak. |

## Biztonság és korlátok

**Az alkalmazást saját felelősségedre használhatod.** A készítő nem vállal felelősséget az alkalmazás használatával összefüggő adatvesztésért.

- Korlátozd az írási jogot a célok gyökérkönyvtáraiban, a logok és az állapotadatok helyén, valamint a konfigurációs fájlon és a futtatott elő- és utóparancsok kódján. A program kiszűri a nyilvánvaló útvonal- és mountütközéseket. A biztonságos működés feltétele, hogy a könyvtárak és a hozzájuk tartozó mountok a mentés teljes ideje alatt rendszergazdai felügyelet alatt álljanak.
- Az alapértelmezett `BACKUP_HOST_ROOT=/` írható bind mounttal adja át a host fájlrendszerét. A konténer hozzáférését szűkítheted kisebb gyökérkönyvtárral, vagy külön read-only bind mountokkal a forrásokhoz és írható mountokkal a célokhoz. A feladat csak a konfigurációjában felsorolt forrásokat járja be.
- Ha nincs rá szükség, hagyd a Docker socketet a mountolt könyvtárfán kívül. Az alapértelmezett Compose-fájlban nincs külön socket mount. A teljes host mountolásakor mégis elérhetővé válhat a host socketje, ha a mountolt könyvtárfában található.
- A mentéshez használj külön SSH-kulcsokat, és független forrásból ellenőrizd a hostkulcsokat. A távoli felhasználó csak a saját mentési könyvtárához és a szükséges parancsokhoz kapjon hozzáférést. Védd a broker hitelesítő adatait, az exportokat, az archívumokat és a logokat. A tar.gz tömörítés a tárolt adatokat nem titkosítja.
- A tükrözés helyben, fájlonként frissíti a célt. A tükör így nem egyetlen időpontról készült snapshot. Ha konzisztens állapot kell, függeszd fel az alkalmazás írásait, exportálj a támogatott klienssel, vagy adj meg fájlrendszer-snapshotot forrásként.
- A jelzőfájl annak a meghajtónak legyen az egyedi azonosítója, amelyen az adat van. A program a konténer által látott mountot ellenőrzi. Az automatikus takarításhoz hagyd meg az archívumok és logok eredeti fájlnévformátumát.
- A sikertelen ütemezett vagy kézi feladatot a program nem ismétli meg automatikusan, és az elmaradt futást sem pótolja. Az MQTT-jelentésekkel nyomon követheted a mentést. Külön visszaállítási próbával ellenőrizd, hogy az adatok és az alkalmazás állapota konzisztens-e.
- További célokkal csökkentheted annak kockázatát, hogy egy példány elvesztésével minden mentés elvesszen. Az azonos hitelesítő adatokkal elérhető vagy írhatóan mountolt példányokat egy feltört fiók vagy zsarolóvírus továbbra is elérheti. Ha módosíthatatlan vagy offline példányt is szeretnél, ahhoz a mentési szolgáltatástól független megoldás kell.

## Futtatás közvetlenül Linuxon

Közvetlen Linux-futtatáshoz telepítsd a szükséges eszközöket. A mentéshez Bash 5 vagy újabb verzió, GNU coreutils, GNU findutils, GNU tar/gzip, util-linux, procps, rsync, OpenSSH-kliens, jq, tzdata, Mike Farah-féle yq v4 és Supercronic kell. Ha MQTT-t használsz, telepítsd a mosquitto-clients csomagot is. Docker CLI akkor kell, ha valamelyik elő- vagy utóparancs a Dockert hívja. A rögzített yq- és Supercronic-verziókat a SHA-256 lenyomatukkal együtt a [Dockerfile](Dockerfile) tartalmazza. Közvetlen futtatáskor a program a host útvonalait és a futtató felhasználó jogosultságait használja.

```bash
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/backupeverything"
export HOST_ROOT=''
export BACKUP_CONFIG="$PWD/config.yaml"
export BACKUP_STATE_DIR="$state_root/state"
export BACKUP_RUN_DIR="$state_root/run"
bash scripts/backup.sh --validate
bash scripts/backup.sh --job documents --dry-run
bash scripts/backup.sh --job documents
bash scripts/entrypoint.sh
```

Futtatás előtt állítsd a konfigurációban megadott log- és kimeneti útvonalakat a kiválasztott felhasználó számára írható könyvtárakra. Ha azt szeretnéd, hogy az ütemező a Linux rendszerrel együtt induljon, add hozzá a használt folyamatfelügyelőhöz.

## Fejlesztés és tesztelés

```bash
docker build -t docker-backup:local .
docker build --target test -t docker-backup:test .
docker run --rm -v "$PWD:/repo:ro" docker-backup:test bash /repo/tests/check.sh
docker run --rm docker-backup:test
bats --print-output-on-failure tests/docker
```

Mindkét tesztimage-ben van Bats, valamint loopback címen elérhető MQTT- és SSH-szolgáltatás. A ShellCheck a modern tesztimage része. A Docker-teszteket Linux hoston futtasd, ahol Bats, jq, Docker és Docker Compose is rendelkezésre áll. A tesztcsomag ideiglenes hostoldali útvonalakon és named volume-okon ellenőrzi a Compose első indítását, a hiányzó mountok kezelését és a konténer újralétrehozását. Van benne valódi, percre ütemezett mentés is.

Futtasd le ugyanezeket a teszteket a Docker Engine 19.03-as hoston is. Így a tényleges kernellel, seccomp profillal és Compose-verzióval ellenőrizheted a működést, a Docker socketet használó hook pedig az API-verzió egyeztetését is próbára teszi. A tesztek elkülönített mintaadatokkal dolgoznak.

```bash
export BACKUP_BASE_IMAGE=rockylinux/rockylinux:8 DOCKER_BUILDKIT=0
docker build --target runtime --build-arg BACKUP_BASE_IMAGE -t backupeverything:legacy .
docker build --target test --build-arg BACKUP_BASE_IMAGE -t backupeverything:legacy-test .
docker run --rm backupeverything:legacy-test
BACKUP_TEST_IMAGE=backupeverything:legacy bats --print-output-on-failure tests/docker
```

A Bash vezérli a mentéshez használt eszközöket. A YAML-t a yq olvassa be, a jq ellenőrzi és JSON-ná alakítja az adatokat. A futások állapota privát volume-on van, a program atomikusan cseréli a JSON-fájlokat. A biztonsági és működési döntések a [DESIGN.md](DESIGN.md) fájlban, a kiadások előzményei a [CHANGELOG.md](CHANGELOG.md) fájlban olvashatók.
