---
slug: betrieb
title: Betrieb & Deployment
description: 'covey im Betrieb: ein Binary plus Postgres, Port 8494, Migrationen beim Start, HTTPS über Reverse-Proxy, Egress-Isolation, Sicherungen und Updates.'
faq:
  - q: Wie viel Arbeitsspeicher braucht ein covey-Server?
    a: 'Die Control Plane selbst ist genügsam — ein Go-Prozess neben Postgres. Der Bedarf entsteht in den Sandboxen: Jede läuft mit einer Node-Runtime, bei Browser-Aufgaben zusätzlich mit chromium. Plane nach gleichzeitig wachen Agenten, nicht nach der Anzahl angelegter.'
  - q: Kann ich covey hinter einen Reverse-Proxy stellen?
    a: Ja, das ist der vorgesehene Weg für HTTPS. Wichtig ist nur, `COVEY_PUBLIC_URL` nicht auf die öffentliche Domain zu setzen, wenn die Sandboxen sie nicht erreichen — diese Variable zeigt nach innen.
  - q: Wie aktualisiere ich ohne Datenverlust?
    a: Binary oder Image tauschen und neu starten; die Migrationen laufen beim Start und sind gegen parallele Starts abgesichert. Vorher die Datenbank sichern, den Master-Key ohnehin aufbewahren. Danach `covey config lint` laufen lassen.
  - q: Läuft covey auch ohne Internetzugang?
    a: Die Plattform ja. Die Agenten brauchen den Modell-Endpunkt — bei harter Egress-Isolation steht der Proxy davor und lässt genau die erlaubten Hosts durch. Ein selbst betriebener Einbettungsdienst hält zusätzlich die Wiki-Suche im Haus.
---

# Betrieb & Deployment

covey ist bewusst langweilig zu betreiben: ein Prozess, eine Datenbank, ein Port. Alles, was darüber hinausgeht, ist optional.

## Was läuft

- **covey** — die Control Plane, hört auf **8494** (API, Oberfläche, Daemon-WebSocket)
- **PostgreSQL** mit `pgvector` — Zustand, Queue, Gedächtnis, Secrets
- **Docker** — für die Sandboxen, gestartet über den Socket des Hosts
- optional **covey-runner** — wenn die Data Plane auf mehrere Maschinen soll

Migrationen laufen beim Start automatisch, abgesichert über ein Advisory Lock; zwei gleichzeitig startende Instanzen migrieren nicht gegeneinander.

## Die Adressen auseinanderhalten

Zwei Variablen sehen ähnlich aus und meinen Gegenteiliges:

- `COVEY_PUBLIC_URL` zeigt **nach innen** — unter dieser Adresse erreichen die **Sandboxen** die Control Plane. Steht hier die Domain der Website, wählen die Container über das offene Netz zurück und scheitern an der Egress-Allowlist.
- `COVEY_SITE_URL` zeigt **nach außen** — die kopierbaren Webhook- und Trigger-URLs, die Adresse im herunterladbaren Skill, die Links in den Mails der Installation. Leer lassen ist der Normalfall; der Server leitet sie aus dem Request ab. Die Einstellung `site.url` (*Installation → Einstellungen*) sagt dasselbe aus dem Produkt heraus und hat Vorrang. Mails brauchen eine der beiden: Die Benachrichtigungsmails werden aus einer Schleife ohne Request verschickt, und Mails zum Zurücksetzen des Passworts und zur Bestätigung werden nur auf einer konfigurierten Adresse gebaut, nie auf dem `Host`-Header des Requests — ohne sie werden sie nicht verschickt.

Beim Start warnt covey, wenn diese beiden Rollen vertauscht aussehen.

## App-Links

Nur für eine Installation, die die covey-App unter ihrem eigenen Host ausliefert — app.covey.work tut das, eine selbst betriebene Instanz normalerweise nicht. Gesetzt, liefert covey `/.well-known/apple-app-site-association` und `/.well-known/assetlinks.json` aus, und iOS und Android öffnen `/pair` (den Kopplungs-QR-Code) und `/team/<id>` (einen Verlauf) in der App statt im Browser. Ungesetzt antworten beide Dateien mit 404, und nichts ändert sich.

- `COVEY_APPLE_APP_ID` — `<TEAM-ID>.<Bundle-ID>`, z. B. `ABCDE12345.work.covey.coveyMobile`
- `COVEY_ANDROID_CERT_SHA256` — die SHA-256-Fingerabdrücke der Signaturzertifikate der App, kommagetrennt
- `COVEY_ANDROID_APP_PACKAGE` — der Paketname; Vorgabe `work.covey.covey_mobile`

## Sprachmodell

Diktat und Besprechungsnotizen der App werden auf dem Gerät mit sherpa-onnx erkannt; das Modell kommt von der Instanz. Beim Start holt covey das Vorgabemodell einmal von festgelegten Adressen bei Hugging Face, prüft jede Datei gegen eine festgelegte SHA-256 und legt es unter `COVEY_DATA_DIR/models/<Name>/` ab. Die App lädt es beim ersten Diktat von `/api/v1/speech/model/file`.

- `COVEY_SPEECH_MODEL` — die Vorgabe: `parakeet` (NVIDIA Parakeet TDT 0.6B v3, 670 MB, CC-BY-4.0: 25 europäische Sprachen), `sensevoice` (FunASR SenseVoice Small, 240 MB, FunASR-Modelllizenz: Chinesisch, Kantonesisch, Japanisch, Koreanisch, Englisch) oder `off`
- `COVEY_SPEECH_MODELS` — die weiteren Modelle, die man in den Einstellungen der App wählen kann, kommagetrennt; Vorgabe `parakeet,sensevoice`. Jedes wird geholt, wenn es zum ersten Mal jemand wählt. Ist die App auf Chinesisch, Japanisch oder Koreanisch eingestellt und kein Modell gewählt, nimmt sie `sensevoice`.

Beide Modelle erkennen die Sprache selbst. Neben dem Sprachmodell bietet die Instanz zwei kleine an, die die App holt, wenn sie sie braucht, beide aus den Releases von sherpa-onnx auf GitHub und genauso festgelegt: das Sprechermodell, das die Stimmen einer Besprechung auseinanderhält (`titanet`, 40 MB), und der Sprachdetektor von Silero, der die Redebeiträge eines Anrufs schneidet (`silero`, 643 KB, MIT). Ohne Internetzugang legst du die Dateien des Modells selbst nach `COVEY_DATA_DIR/models/<Name>/`; sie werden genauso geprüft, und eine Datei mit anderer Prüfsumme wird entfernt statt ausgeliefert.

## Stimmen-Anbieter

Ein Anruf spricht die Antworten eines Agenten über den Stimmen-Anbieter der Organisation, die einzige Quelle der Stimmen von covey: einen beliebigen OpenAI-kompatiblen Sprachserver (`/v1/audio/speech` und `/v1/audio/transcriptions`, wenn dort auch erkannt werden soll). Eingerichtet wird er unter **Administration → Stimmen-Anbieter**: Basis-URL, Standardmodell und -stimme und der Schlüssel, der als Secret `voice_provider_key` der Organisation liegt und nie wieder angezeigt wird. **Testen** lässt den Anbieter einen Satz mit den gespeicherten Einstellungen sprechen und sagt, ob es geklappt hat; kein Ton wird aufbewahrt. Eine Organisation, die für ihre Engine bereits ein Seven-AI-Token hält (`educa_seat_token` oder `educa_api_token`), spricht ohne diese Einstellung über Seven AI, unter `COVEY_EDUCA_BASE_URL` in der Umgebung der Steuerebene oder beim gehosteten `https://api.educaai.de`. Ohne beides, und solange der Anbieter nicht erreichbar ist, spricht der Mac mit seiner eigenen Sprachausgabe, und der Anruf sagt das. Die Apps erreichen den Anbieter nie; die Steuerebene fragt ihn für sie an, 30 Anfragen je Minute und Platz. Anrufe beim Anbieter erkennen ist ein eigener Schalter, standardmäßig aus: eingeschaltet verlässt der Ton jedes Redebeitrags das Gerät zu diesem Server.

## Push-Mitteilungen

Jede neue Nachricht in einem Gespräch wird dessen Personen gemeldet — nicht dem, der sie geschrieben hat, nicht dem, der das Gespräch stumm geschaltet hat, und nicht dem, der schon darüber hinaus gelesen hat. Dazu gehört, was ein Agent antwortet, und was eine Aufgabe, die in diesem Gespräch entstand, zurückmeldet: ihr Ergebnis, ihren Fehler, ihre Rückfrage. Eine Aufgabe von anderswo (aus dem Backlog, von einem Webhook, aus einem Heartbeat) meldet nichts, außer einer Rückfrage, an der sie hängt: Die geht in das direkte Gespräch des Agenten mit dem Menschen, an den er berichtet, und wird diesem gemeldet. Die iPhone- und die Android-App bekommen die Mitteilungen über Firebase Cloud Messaging, das die eines iPhones an Apple weitergibt; die Mac-App zeigt sie selbst an, solange sie läuft. Die Windows-App bekommt keine. Woher die Apps kommen und wie man sie koppelt: [Die covey-App](apps.md).

Google stellt der App nur zu, wer ein Dienstkonto des Firebase-Projekts der App hat, und Firebase erreicht das iPhone nur mit dem APNs-Schlüssel, den der Herausgeber der App in dieses Projekt hochgeladen hat (Firebase-Konsole, Projekteinstellungen, Cloud Messaging, Apple-App-Konfiguration). Die Instanz selbst braucht keinen Apple-Schlüssel. Eingestellt wird das unter **Verwaltung → Plattform**, Reiter **Push**, von einer Administratorin der Installation, und eine Änderung gilt nach wenigen Sekunden, ohne Neustart:

- **Direkt**, mit eigenem Dienstkonto: Sein JSON-Schlüssel (Firebase-Konsole, Projekteinstellungen, Dienstkonten) wird auf dieser Seite hochgeladen, geprüft und mit dem Master-Key versiegelt gespeichert; die Seite nennt Projekt und Konto, nie den Schlüssel. Das Hochladen stellt den Modus nicht von selbst um — **Direkt** wählen und speichern. Das geht nur für Apps, die mit der `google-services.json` und der `GoogleService-Info.plist` dieses Projekts gebaut sind. **Prüfen** holt mit dem gespeicherten Konto ein Zugriffstoken bei Google; das belegt das Konto, nicht den APNs-Schlüssel, den erst die erste Mitteilung an ein iPhone belegt.
- **Über ein Relay**, ohne Dienstkonto: Das Relay (Vorgabe `https://app.covey.work`, das das Dienstkonto der App-Builds des Projekts hat) nimmt die Mitteilung an und gibt sie an Firebase weiter. In diesem Modus startet eine Installation, an der nichts eingestellt ist. Eine Instanz, die direkt schickt, wird mit **Für andere Installationen weiterleiten** selbst zu so einem Relay; sie nimmt nur die festen Felder einer Mitteilung an, in der Länge begrenzt und je Adresse gedrosselt.
- **Aus**: Es geht nichts hinaus; die Apps zeigen Neues, wenn sie geöffnet werden.

Für eine Installation, die als Code konfiguriert ist, gibt die Umgebung die Vorgaben, und ein auf der Seite gesetzter Wert hat Vorrang: `COVEY_FCM_CREDENTIALS_FILE` (das JSON des Dienstkontos), `COVEY_PUSH_RELAY` (das Relay; `off` schaltet Push ab, solange kein Dienstkonto da ist), `COVEY_PUSH_RELAY_ACCEPT=true` (für andere weiterleiten). Dieselben Schlüssel sind Einstellungen (`push.mode`, `push.relay_url`, `push.relay_accept`, `push.fcm_credentials`) und lassen sich mit `covey settings` setzen. Solange niemand einen Modus gewählt hat, heißt ein Dienstkonto (aus der Datei oder auf der Seite hochgeladen) direkt, und eine Instanz, deren Relay ihre eigene `COVEY_PUBLIC_URL` ist, sendet direkt statt an sich selbst. Eine Relay-Adresse, die die eigene ist, wird abgelehnt, und die Seite und `covey doctor` sagen, wenn Push so nicht funktionieren kann.

Von Haus aus sagt eine Mitteilung nur, wer was getan hat („Bea hat eine Rückfrage“), in der Sprache des Geräts, und vom Inhalt verlässt nichts die Instanz: Unterwegs sind das Token des Geräts, der Name des Agenten und die Art des Ereignisses, die Zahl des Ungelesenen, die ID des Agenten und der gewählte Ton. Unter **Verwaltung → Administration**, Reiter **Profil**, Karte **Push-Mitteilungen**, kann eine Organisation die erste Zeile des Gesagten mitschicken lassen. Diese geht dann über Google, Apple und gegebenenfalls über das Relay.

## Persönliche Workspaces

Jedes Konto hat neben seinen Organisationen einen eigenen Workspace, mit einem Assistenten und Platz für drei Agenten. Die Modelle bezahlst du, deshalb beginnt er mit einem Limit von 0 $, und bis du etwas anderes festlegst, läuft nichts. Unter **Installation → Workspaces**:

- Unter **Modellzugang → Dienst** wählst du einen Anthropic-API-Schlüssel, einen kompatiblen Dienst oder ein Claude-Abo. Bei **Persönliches Claude-Abo** arbeitet nur der Workspace der Person, die den Token hinterlegt hat.
- Hat Anthropic das Abo ausdrücklich für die gemeinsame Nutzung freigegeben, wähle **Gemeinsames Claude-Abo**, gib den dafür vorgesehenen Token ein und klicke auf **Speichern**. Alle persönlichen Workspaces greifen dann über covey auf das Modell zu. Der Token bleibt auf dem Server. Ein zuvor hinterlegter persönlicher Token wird nie automatisch übernommen. Über **Entfernen** beendest du den gemeinsamen Zugriff.
- **Limit pro Person**, in Dollar pro Monat, für alle und bei Bedarf für eine einzelne Person. Ist es aufgebraucht, warten die Agenten dieser Person bis zum Monatsersten.
- **Limit für alle zusammen:** was alle Workspaces ohne eigenes Limit in einem Monat verbrauchen dürfen. Ist es erreicht, warten ihre Agenten bis zum Monatsersten; wer ein eigenes Limit hat, arbeitet weiter. Was gelöschte Konten verbraucht haben, zählt weiter mit. Leer, so ist es ab Werk, gibt es kein solches Limit.
- **Zahl der Agenten** für eine einzelne Person; ohne Angabe gelten drei.
- **Upgrade-Anfragen:** eine E-Mail-Adresse. Ist sie eingetragen, hat jeder Workspace einen Knopf *Upgrade*, der dir schreibt, was die Person braucht, höchstens einmal pro Woche. Du antwortest und stellst Limit und Zahl der Agenten ein. Leer, so ist es ab Werk, gibt es keinen Knopf.
- **Der Schalter**, der die Workspaces für die Installation abstellt. Was darin liegt, bleibt erhalten.

Du siehst den Verbrauch und die Zahl der Agenten, nicht den Inhalt. *Hineinsehen* ist für Notfälle: Es fragt nach einem Grund, öffnet den Workspace für eine Stunde zum Lesen und benachrichtigt die Person.

Die Agenten eines Workspace erreichen das öffentliche Internet und keine privaten Adressen. Auf der kooperativen Stufe bindet das nur Programme, die den Proxy benutzen. Wähle deshalb die harte Stufe, bevor du Workspaces Leuten anbietest, denen du nicht vertraust (siehe [Egress-Isolation](#egress-isolation)).

### Registrierung für alle öffnen

Eine Installation nimmt keine Registrierungen an, bis du es festlegst. Steht `signup.mode` unter **Installation → Einstellungen** auf `open`, kann jeder ein Konto anlegen, im Browser und in der App; mit `waitlist` braucht es einen Code. Wer sich registriert, bestätigt die eigene Adresse und bekommt einen persönlichen Workspace, keine Organisation. Ändern lässt sich der Modus erst, nachdem eine Testmail angekommen ist (siehe [Mail](mail.md)).

Setze vorher das Limit pro Person und das Limit für alle zusammen: Das erste darf jedes neue Konto ausgeben, erst das zweite begrenzt die Summe. Wähle außerdem die harte Egress-Stufe.

### Personen in eine Organisation einladen

Unter **Administration → Mitglieder** schickt *Einladen* jemandem einen Link in die Organisation, mit der Rolle, die du wählst. Die Person meldet sich an oder erstellt ein Konto und nimmt an; bis dahin hat sie keinen Zugang. Der Link gilt sieben Tage und funktioniert einmal. Offene Einladungen stehen unter den Mitgliedern, dort sendest du sie erneut oder ziehst sie zurück. Wer sich mit der eingeladenen Adresse anmeldet, findet die Einladung auch ohne den Link, im Browser und in den Einstellungen der App.

Dafür braucht es [E-Mail](mail.md) und `site.url`. Steht `signup.mode` auf `off`, kann nur annehmen, wer schon ein Konto hat; für alle anderen gibt es *Person hinzufügen*.

### Anmelden mit Apple und Google

Aus, bis du covey beim Anbieter registrierst und unter **Installation → Einstellungen** einträgst, was du dort bekommst. Die Seite zeigt die Weiterleitungsadresse, die der Anbieter braucht. `site.url` muss gesetzt sein, und Apple nimmt nur https und kein `localhost`.

- **Apple** (setzt das Apple Developer Program voraus): eine App-ID mit *Sign in with Apple*, eine zugehörige Services-ID mit deiner Domain und der Weiterleitungsadresse und ein Schlüssel mit *Sign in with Apple*. Du trägst die Services-ID, die Team-ID, die Schlüssel-ID und den Inhalt der `.p8`-Datei ein, die Apple nur einmal herunterladen lässt. Für Mails an Menschen, die ihre Adresse verbergen, trägst du dort unter *Sign in with Apple for Email Communication* auch die Absenderadresse von covey ein.
- **Google:** ein OAuth-Client vom Typ *Webanwendung* in der Google Cloud Console. Es darf derselbe sein, über den Menschen ihre Konten verbinden; dann ergänzt du dort diese Weiterleitungsadresse.

Wer hineinkommt:

- Wer ein Konto hat, verbindet Apple oder Google im Profil und meldet sich danach damit an. Betreibt der Anbieter das Postfach selbst (iCloud, Gmail, Google Workspace), findet covey das Konto mit derselben Adresse auch ohne diesen Schritt. Systemadministratoren verbinden es immer selbst.
- Neu kommt niemand hinein, solange `signup.mode` nicht auf `open` steht. Bei `waitlist` bleibt die Registrierung mit Code der einzige Weg.
- Eine Adresse, deren Organisation Single Sign-on vorschreibt, meldet sich weiter dort an.
- Die App bietet auf ihrem ersten Bildschirm dieselben Anbieter an, ohne weitere Einrichtung: Sie öffnet die Anmeldung der Instanz in einem Fenster des Systems oder im Browser und bekommt einen eigenen API-Schlüssel, der unter **Profil & Einstellungen** steht und dort widerrufen werden kann.
- Wer Apple trennt oder sein Konto löscht, dessen Anmeldung widerruft covey auch bei Apple.

## HTTPS

Ein Reverse-Proxy davor, TLS dort terminieren, `COVEY_PUBLIC_URL` beziehungsweise `COVEY_SITE_URL` passend setzen. Das sichere Cookie schaltet sich dann von selbst ein. Für die Datenbank `sslmode=require` oder höher.

Adressen, die eine Organisation einträgt — die Basis-URL eines Zielsystems, ein MCP-Server, der Sprachanbieter —, ruft die Steuerungsebene selbst ab und verweigert dabei Loopback-, Link-Local- und Multicast-Ziele, geprüft im Moment des Verbindens. Geht die Steuerungsebene selbst über einen HTTP-Proxy hinaus (`HTTPS_PROXY`), wird das Ziel geprüft, bevor der Proxy gefragt wird; ein Name, den nur der Proxy auflösen kann, bleibt dem Proxy überlassen. Private Netze bleiben erreichbar, für ein selbst betriebenes Zielsystem im Firmennetz. Ein Zielsystem, das wirklich auf demselben Host läuft, etwa ein lokales Demo-Double, wird mit `COVEY_OUTBOUND_ALLOW` erlaubt (Adressen oder CIDRs, durch Kommas getrennt).

## Egress-Isolation

Mit dem Docker-Provider von Haus aus an: Eine Sandbox erreicht nur die Hosts auf der Allowlist ihres Agenten — die Basisliste der Organisation (vorbelegt mit `api.anthropic.com`), die zugewiesenen Vorlagen und die eigenen Hosts des Agenten. `COVEY_EGRESS_ENFORCE=false` schaltet das ab; die Listen bleiben dann erhalten, werden aber nicht angewandt, und `covey serve` und `covey doctor` sagen das. Ein Provider, der nicht durchsetzen kann, sagt dasselbe, statt offen zu laufen. `GET /api/v1/egress` beantwortet mit `enforced`, ob es auf dieser Instanz greift.

Zwei Stufen, und nur die zweite hält Datenabfluss auf.

- **Kooperativ** (`COVEY_EGRESS_ISOLATION=proxy`, die Vorgabe): Der Sandbox wird *gesagt*, einen Proxy zu benutzen, der die Allowlist durchsetzt (`HTTP_PROXY`/`HTTPS_PROXY`). Werkzeuge, die die Variablen beachten, bleiben auf der Liste. Direkte Verbindungen verhindert sie nicht: Ein Agent — oder Code, den er ausführt —, der einen Socket zu einer Adresse seiner Wahl öffnet, kommt hinaus, und die Allowlist sieht es nie. Diese Stufe hält gutwilligen Verkehr in der Spur; sie **hindert eine Sandbox nicht daran, Daten anderswohin zu schicken**.
- **Hart** (`COVEY_EGRESS_ISOLATION=network`): Die Sandbox hängt in einem internen Docker-Netz ohne Weg ins Internet, und der Proxy-Container ist ihr einziger Ausgang. Eine direkte Verbindung führt nirgendwohin. Das ist die Stufe für den Fall, dass die Allowlist eine Grenze sein soll. Sie braucht `COVEY_PUBLIC_URL` über https und ein Image für den Proxy-Container: `covey-egress:latest` (`make egress-image`) oder das, was `COVEY_EGRESS_PROXY_IMAGE` nennt. Coveys eigenes Image taugt dafür, und `docker-compose.deploy.yml` benutzt es. Die Compose-Dateien geben die Variable aus der `.env` weiter.

Node-Programme beachten die Proxy-Variablen nur auf Anweisung, deshalb bekommt jede Sandbox mit Proxy auch `NODE_USE_ENV_PROXY=1` (ab Node 22.21 oder 24.5). Die JVM hat eigene Einstellungen. Auf der harten Stufe bekommt eine Sandbox sie für Gradle samt Wrapper in `GRADLE_OPTS`; eine Engine-Variable dieses Namens ersetzt sie. Maven und andere Java-Programme müssen eingerichtet werden, sonst erreichen sie dort nichts.

`covey doctor` sagt, welche der beiden gilt.

Der Proxy prüft die Adresse, zu der ein erlaubter Name aufgelöst wird, im Moment des Verbindens und verweigert Loopback-, Link-Local- und Multicast-Ziele — ein Name, dessen DNS-Antwort sich ändert, führt eine Sandbox so weder zu den Diensten des Hosts noch zum Metadaten-Endpunkt der Cloud. Private Netze bleiben für erlaubte interne Hosts erreichbar. `COVEY_OUTBOUND_ALLOW` nennt auch hier die Ausnahmen; auf der harten Stufe gibt covey die Variable an den Proxy-Container weiter.

Der kooperative Proxy läuft im covey-Prozess. Läuft covey selbst in einem Container, erreichen die Sandboxen ihn nur über einen veröffentlichten Port: `COVEY_EGRESS_LISTEN_ADDR` legt seine Adresse fest, und der Host muss denselben Port veröffentlichen. Die Compose-Dateien tun beides (`:8495`, `8495:8495`). Ohne das eigene Token einer Sandbox antwortet der Proxy mit 407.

Ein entfernter Runner wendet dieselben Einstellungen auf seinem eigenen Host an — Einzelheiten auf der englischen Seite [Runners](../../en/operations/runner.md#egress-on-a-runner-host).

Beim Update einer Installation, die mit offenem Egress lief: Vor dem Neustart die Allowlists prüfen (`GET /api/v1/egress`, die eigenen Hosts je Agent unter *Einstellungen → Egress* auf der Agentenseite) — Verkehr zu Hosts, die dort nicht stehen, wird danach abgewiesen. Wer das alte Verhalten behalten will, setzt `COVEY_EGRESS_ENFORCE=false` (in der `.env` der Compose-Installation). Einzelheiten stehen auf der englischen Seite [Upgrading](../../en/operations/upgrade.md).

## Grenzen der Sandbox

Eine Sandbox startet ohne jede Capability, mit `no-new-privileges` (ein setuid-Programm im Image führt nicht mehr zu root) und mit einer Grenze von 4096 Prozessen und Threads, damit eine Sandbox den anderen nicht die Prozesstabelle des Hosts nimmt. Die Arbeitsplatz-Images laufen als Nicht-root-Benutzer `agent` und brauchen keine Capability. Ein eigenes Image muss es genauso halten: eines, das als root startet und dann den Benutzer wechselt, wie viele Datenbank-Images, startet als Sandbox nicht. Die Dienste neben einer Sandbox sind davon nicht betroffen.

Eine Speichergrenze je Sandbox ist ab Werk aus. `COVEY_SANDBOX_MEMORY` setzt eine in Dockers Schreibweise (`4g`, `512m`); ein entfernter Runner liest die Variable auf seinem eigenen Host. Die Compose-Installation (`docker-compose.deploy.yml`) setzt `8g`, weil sich die Sandboxes dort die Maschine mit Control Plane und Datenbank teilen; `COVEY_SANDBOX_MEMORY=` ohne Wert in der `.env` hebt die Grenze auf. Sie gilt je Sandbox: Plane Platz für so viele ein, wie gleichzeitig arbeiten.

Auch die CPU ist ab Werk frei, mit zwei Einstellungen für zwei Fragen. `COVEY_SANDBOX_CPUS` ist eine Obergrenze in Kernen Rechenzeit (`2`, `1.5`, Dockers `--cpus`), verteilt über alle Kerne und nie mehr. `COVEY_SANDBOX_CPU_SHARES` ist ein Gewicht gegenüber allem anderen auf dem Host (Dockers `--cpu-shares`; Standard 1024, weniger gibt nach). Solange CPU frei ist, ändert es nichts; es greift erst, wenn sie knapp wird. Auf einem Host mit weiteren Diensten heißt das Paar: Eine Sandbox darf bis zu zwei Kerne nutzen und tritt als Erste zurück. Ein Wert in falscher Form oder eine Obergrenze über der Kernzahl des Hosts beendet den Prozess beim Start. Wie die Speichergrenze gelten beide für die Sandbox, nicht für die Dienste daneben.

## Sicherungen

Zwei Dinge: die Postgres-Datenbank und der `COVEY_MASTER_KEY`. Ohne den Schlüssel ist ein Datenbank-Backup zwar vollständig, aber jedes Secret darin unlesbar. Die Homes der Agenten (`COVEY_DATA_DIR`) sind nützlich, aber wiederherstellbar — sie enthalten Arbeitsstände, keinen unersetzlichen Zustand.

## Updates

Neues Binary oder neues Image, Prozess neu starten; die Migrationen laufen mit. Nach einem Update lohnt ein Blick mit

```
covey config lint
```

Das ändert nichts, sondern meldet Konfigurationen, die mit der neuen Fassung nicht mehr gut zusammengehen: zu kurze Heartbeat-Takte, blockierende Aufgaben an Systemen ohne Webhook, Boards mit Spalten, die Aufgaben statt Zuständen benennen, häufige Turn-Abbrüche. Der Exit-Code ist 1, wenn es Befunde gibt — ein Upgrade-Skript kann darauf reagieren.

## Beobachten

`covey version` beantwortet, welcher Stand läuft; dieselbe Angabe steht in der Startzeile und unten in der Oberfläche. Kosten, Tokens und Läufe stehen in der Oberfläche je Agent und je Modell. Das Request-Log zeigt die HTTP-Ränder — was hereinkam, was hinausging.

## Weiter

- [Schnellstart (Docker)](../getting-started/quickstart.md) — die Installation
- [Architektur-Überblick](../introduction/architecture.md) — warum die Sandbox ein Geschwister-Container ist
- [Guard-Rails & Kontrolle](../concepts/guard-rails.md) — Not-Aus und Aufzeichnung
