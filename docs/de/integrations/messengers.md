---
slug: messengers
title: Telegram
description: Schreib deinen Agenten aus Telegram und bekomm ihre Antworten dort. Eingerichtet mit einem Bot-Token, ohne öffentliche Adresse.
faq:
  - q: Muss covey dafür aus dem Internet erreichbar sein?
    a: Nein. covey holt die Nachrichten selbst bei Telegram ab. Eine ausgehende Verbindung zu api.telegram.org genügt.
  - q: Kann jemand, der den Bot findet, meinen Agenten schreiben?
    a: Nein. Der Bot gibt nur Nachrichten aus Chats weiter, die jemand mit einem Code aus dem eigenen Profil verbunden hat. Alle anderen bekommen einen Hinweis und erreichen niemanden.
  - q: Wo werden die Nachrichten gespeichert?
    a: Wie immer in covey und zusätzlich bei Telegram. Deshalb muss eine Organisation es erst erlauben.
---

# Telegram

Du sitzt im Zug und willst wissen, ob das Angebot raus ist. Du schreibst deinem
Agenten in Telegram wie einer Kollegin, und er antwortet dort. Dasselbe Gespräch
steht in covey, am Schreibtisch machst du also einfach weiter.

## 1. Einrichten (Betreiber)

1. Öffne in Telegram einen Chat mit **@BotFather**, schick `/newbot` und wähle
   einen Namen. Du bekommst einen Token.
2. Trag ihn in covey auf der Plattform-Seite unter **Einstellungen** im
   Abschnitt **Telegram** ein. Danach steht dort, welcher Bot antwortet oder
   warum keiner.

Ein Bot genügt für die ganze Installation. Nimm für jede Installation einen
eigenen: Telegram gibt jede Nachricht nur an einen Empfänger heraus.

## 2. Erlauben (Organisation)

In einer Organisation ist es zunächst aus. Du schaltest es unter **Verwaltung →
Einstellungen** im Abschnitt **Messenger** ein. Dort legst du auch fest, ob man Freigaben in
Telegram erteilen darf. In einem persönlichen Workspace ist es von Anfang an
erlaubt.

## 3. Deinen Chat verbinden

Wähle in deinem Profil unter **Messenger** den Knopf **Verbinden** und öffne den
Link. Aus der App kommst du für diesen Schritt in dein Profil im Browser. Tippe
in Telegram auf **Starten**. Der Bot antwortet mit der Adresse des
covey-Kontos, mit dem er jetzt verbunden ist. Der Link gilt zehn Minuten und für
einen Chat.

Trennen kannst du es an derselben Stelle oder mit `/unlink` an den Bot.
Blockierst du den Bot, endet die Verbindung mit der nächsten Nachricht, die er
zustellen will.

## 4. Schreiben

| Du schickst | Was passiert |
|---|---|
| eine Nachricht | geht an den Agenten, mit dem du gerade schreibst |
| „Mira, …“ oder „@Mira …“ | geht an Mira, und das Folgende auch |
| eine Antwort auf eine Nachricht | geht an den Agenten, der sie geschrieben hat |
| ein Foto, eine Datei | geht an den Agenten, bis zu 10 Dateien und 10 MB je Nachricht |
| eine Sprachnachricht | wird verschriftlicht, wenn deine Organisation das eingeschaltet hat, sonst kommt sie als Datei an |
| `/agents` | zeigt, wem du schreiben kannst |

Bietet ein Agent Antworten an, erscheinen sie als Knöpfe. Wurde eine Frage
woanders beantwortet, verschwinden sie.

Was du in Telegram fragst, wird in Telegram beantwortet. Wenn du willst, kommt
dort auch an, was du nicht dort gefragt und eine Minute lang nicht gelesen hast.
Das schaltest du in deinem Profil ab.

## Was in covey bleibt

- **Passwörter, persönliche Angaben und Konten.** Die Frage kommt in Telegram
  an, das Formular steht in covey.
- **Käufe.** Du gibst sie immer in covey frei.
- **Freigaben, die zu lang sind, um sie ganz zu zeigen.** Was du nicht
  vollständig siehst, gibst du dort nicht frei.

Für alles andere gelten dieselben Regeln wie in covey: wer einem Agenten
schreiben darf, wer freigeben darf, die Leitplanken und der Stopp-Schalter.

## Was du wissen solltest

- Nachrichten an einen Bot speichert Telegram, und sie sind nicht
  Ende-zu-Ende-verschlüsselt.
- Der Bot arbeitet in privaten Chats, nicht in Gruppen.
- Wer dein entsperrtes Handy hat, kann als du schreiben. Geht es verloren, trenn
  Telegram in deinem Profil.
