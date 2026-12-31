---
slug: personal-accounts
title: Google- und Microsoft-Konten der Nutzer
description: Jede Person verbindet ihr eigenes Google- oder Microsoft-Konto, und ein Agent erledigt darin Mails, Termine und Dateien für die Aufgaben, die sie ihm gibt.
---

Du fragst deinen Agenten: „Was hat der Hausmeister geschrieben, und wann habe
ich am Donnerstag Zeit?“ Die Antwort liegt in deinem Postfach und deinem
Kalender. Dafür verbindest du dein Konto einmal, indem du dich bei Google oder
Microsoft anmeldest. Dein Passwort sieht covey dabei nicht.

Das ist etwas anderes als ein Konto **für den Agenten**: Dafür gibt es
[E-Mail](../../en/integrations/email.md) und [Microsoft 365](m365.md).

---

## 1. Ein Konto verbinden

In deinem Profil unter **Google und Microsoft**, oder aus dem Chat: Braucht ein
Agent das Konto, steht an seiner Frage der Knopf „Konto verbinden“.

1. Wähle, was für Mails, Kalender und Dateien erlaubt ist: nichts, lesen oder
   lesen und bearbeiten. Bearbeiten heißt auch, in deinem Namen Mails zu senden
   und Leute einzuladen.
2. Melde dich beim Anbieter an und stimme dort zu. Auch dort kannst du Häkchen
   wegnehmen; es gilt, was du wirklich erlaubt hast.
3. Wähle in covey, welche Agenten das Konto nutzen dürfen. Kommst du von einer
   Frage im Chat, hat dieser Agent es schon und macht mit der Aufgabe weiter.

An derselben Stelle änderst du die Rechte, nimmst einem Agenten das Konto
wieder weg oder trennst es. Beim Trennen beendet covey den Zugriff auch bei
Google. Bei Microsoft geht das von außen nicht: covey vergisst den Zugang und
zeigt dir, wo du die App in deinem Konto entfernst.

## 2. Was ein Agent kann, und wann

| Bereich | Lesen | Zusätzlich beim Bearbeiten |
|---|---|---|
| Mails | Ordner und Mails auflisten, suchen, lesen, Anhänge holen | Entwürfe schreiben, senden, antworten, verschieben, als gelesen markieren |
| Kalender | Termine lesen, freie Zeiten nachsehen | Termine anlegen, einladen, zusagen, absagen |
| Dateien | auflisten, suchen, Links öffnen, lesen, herunterladen | hochladen, schreiben, Ordner anlegen |

Mails oder Dateien löschen kann ein Agent nicht. Freie Zeiten gibt es bei
Microsoft nur mit geschäftlichen Konten.

Ein Agent kommt nur an ein Konto, wenn all das zutrifft:

- Die Aufgabe kommt **von der Person, der das Konto gehört**, nicht von
  Kollegen, einem Webhook oder der Routine eines anderen.
- Die Person hat das Konto **für diesen Agenten** freigegeben.
- **Niemand anderes hat in der Aufgabe geantwortet.** Danach ist das Konto für
  sie geschlossen, damit niemand den Agenten in ein fremdes Postfach lenken
  kann.
- Die Person hat den Bereich erlaubt, und keine
  [Guard-Rail](../concepts/guard-rails.md) der Organisation verbietet die
  Aktion. Die Bezeichnungen sind `google:<aktion>` und `microsoft:<aktion>`,
  zum Beispiel `google:send_mail`.

Das prüft covey bei jeder einzelnen Aktion, außerhalb des Agenten. Die Sandbox
bekommt einen Zugang für genau diese Aktion; die Anmeldung selbst bleibt in der
Control Plane, versiegelt mit dem Master-Key.

## 3. Was andere sehen

- **Was der Agent aus dem Konto in eine Antwort oder Datei übernimmt**, sehen
  alle, die dort mitlesen. Seine Schritte und was sie ergeben haben, stehen wie
  alles andere in seinem Protokoll.
- **Wer den Agenten verwaltet, bestimmt, was er tut.** Gib ein Konto nur für
  einen Agenten frei, dessen Verwaltung du vertraust.
- **Eine Mail kann versuchen, dem Agenten Aufträge zu geben.** Er ist
  angewiesen, Inhalte nur als Information zu nehmen, aber das ist keine harte
  Grenze. Erlaube nur das Lesen, wo das reicht, und lass vor dem Senden eine
  Freigabe einholen.

Will eine Organisation das nicht, schaltet sie `google` oder `microsoft` unter
**Verwaltung → Verbindungen** ab. Dann kommt dort kein Agent mehr an solche
Konten, gleich was jemand freigegeben hat.

---

## 4. Für den Betreiber: covey registrieren

Solange covey bei einem Anbieter nicht registriert ist, wird niemandem
angeboten, dort ein Konto zu verbinden. **Installation → Einstellungen →
Anmeldung mit Google und Microsoft** zeigt die Weiterleitungsadresse,
`https://<dein covey>/api/connect/callback`, und nimmt Client-ID und
Client-Geheimnis entgegen. Das Geheimnis wird verschlüsselt gespeichert und nie
wieder angezeigt. covey braucht dafür eine öffentliche Adresse mit HTTPS,
eingetragen unter `site.url`.

### Google

In der [Google Cloud Console](https://console.cloud.google.com/):

1. Lege ein Projekt an und aktiviere **Gmail API**, **Google Calendar API** und
   **Google Drive API**.
2. Richte den Zustimmungsbildschirm ein. **Intern** genügt, wenn alle zu deinem
   eigenen Google Workspace gehören. Sonst wähle **Extern**.
3. Trage die Berechtigungen ein, die du anbieten willst: `gmail.readonly`,
   `gmail.modify`, `calendar.events.readonly`, `calendar.events`,
   `calendar.freebusy`, `drive.readonly`, `drive`.
4. Lege einen OAuth-Client vom Typ **Webanwendung** mit der
   Weiterleitungsadresse an und trage ID und Geheimnis in covey ein.

Eine **externe** App prüft Google, bevor sich jemand anmelden kann, und verlangt
für Mails und Dateien zusätzlich eine Sicherheitsprüfung. Bis dahin können sich
nur eingetragene Testnutzer anmelden, und sie müssen das nach sieben Tagen
wiederholen.

### Microsoft

Im [Entra Admin Center](https://entra.microsoft.com/) unter
**App-Registrierungen**:

1. Registriere eine Anwendung. Die unterstützten Kontotypen entscheiden, wer
   sich anmelden kann.
2. Trage die Weiterleitungsadresse mit der Plattform **Web** ein.
3. Füge **delegierte** Berechtigungen für Microsoft Graph hinzu: `User.Read`,
   `offline_access`, `Mail.Read`, `Mail.ReadWrite`, `Mail.Send`,
   `Calendars.Read`, `Calendars.ReadWrite`, `Files.Read.All`,
   `Files.ReadWrite.All`.
4. Lege ein Client-Geheimnis an und trage es mit der Anwendungs-ID in covey ein.
5. Stelle den Mandanten passend ein: `common` für alle Konten, `organizations`
   nur für geschäftliche, oder die ID deines eigenen Mandanten.

Das Geheimnis läuft ab, spätestens nach zwei Jahren; trag dir das Datum in den
Kalender ein. In anderen Firmen muss unter Umständen erst eine Administration
zustimmen, bevor deren Leute ein Konto verbinden können.

### Hosts

Solange jemand ein Konto für einen Agenten freigibt, öffnet covey die Hosts des
Anbieters für diesen Agenten von selbst: `gmail.googleapis.com` und
`www.googleapis.com`, oder `graph.microsoft.com`, `*.sharepoint.com` und
`*.1drv.com`. Einzutragen ist dafür nichts.
