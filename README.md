<p align="center">
  <img src="docs/images/bubble.png" width="420" alt="The Snart bubble during a French call">
</p>

<h1 align="center">Snart</h1>

<p align="center">
  <b>Talk across languages, in your own voice.</b><br>
  A small Mac and Windows app by <a href="https://cognivexai.eu">CognivexAI</a> for calls in 7 languages: English, French, Italian, German, Vietnamese, Tamil and Hindi.<br>
  <sub><i>Snart</i> is <i>trans</i> backwards, from <i>translation</i>.</sub>
</p>

<p align="center">
  <a href="https://github.com/Mugeshgithub/snart/releases/latest"><b>Download for Mac</b></a> ·
  <a href="#snart-for-windows"><b>Windows</b></a> ·
  <a href="#set-it-up-in-5-minutes">Set it up</a> ·
  <a href="#using-it-on-a-call">Use it on a call</a> ·
  <a href="https://snart.cognivexai.eu">snart.cognivexai.eu</a>
</p>

> **Inspired by Cicada.** Snart is built on [Cicada](https://github.com/wquguru/cicada), the open-source meeting interpreter by wquguru (Apache License 2.0). Cicada did the hard groundwork: live subtitles from your Mac's sound, meeting notes, and speaking a translation into a call. Snart takes that base and shapes it for a different use. See [What Snart changes](#what-snart-changes-from-cicada).

Snart is a modified version of Cicada, shared under the same Apache 2.0 license. Cicada's authors are not responsible for Snart.

---

## What it does

- **They speak, you read.** Whatever the other side says on Zoom, Meet, Teams, WhatsApp Web or any browser call shows up as live subtitles in your language, in a small floating bubble.
- **You speak, they hear you in their language, in your voice.** Go hands-free (the default) or hold the right ⌥ key, and talk. The translation is spoken into the call in your own cloned voice or one of 6 natural voices.
- **Clean speech.** "Um", stutters and words said twice by accident are left out, and a correction like "Tuesday, no, Wednesday" comes out as "Wednesday". Your tone and emphasis stay.
- **Quick.** In hands-free, Snart starts translating while you pause and speaks the moment the pause ends. Tap the right ⌥ key (or the arrow in the bubble) to send a sentence straight away.
- **Any pair of 7 languages.** Tamil is heard as people really speak it, Tanglish included, and spoken back the same way, not as formal written Tamil.
- **Pause, type, keep the transcript.** Pause without ending the call, type a line instead of speaking it, and keep the whole transcript after you end the call.
- **Notes and past meetings.** Every call is saved on your Mac with a transcript and short notes.
- **Updates itself.** Settings › General › Check for Updates… › Install and Reopen.

## Two ways to use it

| | **Snart account** | **Your own keys** |
|---|---|---|
| Setup | Sign in with your email (a 6-digit code). Nothing else. | Paste an AI key (Anthropic, OpenAI or OpenRouter) and an ElevenLabs key and voice. |
| Cost | **Free:** 30 minutes a month per computer, 6 voices. **Pro:** €12 a month for 3 hours and your own cloned voice; 30 extra minutes €3. | No limit from us; you pay the providers directly. |
| Where audio goes | Through Snart's server in the EU to its providers (see [Privacy](#privacy)). | Straight from your computer to the providers you chose. |

Your meetings and notes stay on your computer either way.

## What you need

| | |
|---|---|
| A Mac with Apple silicon (M1 or later) | macOS 14.4 or newer |
| Or a Windows PC | Windows 10 (2004) or Windows 11, normal (x64) or ARM |
| An email address | To sign in to a Snart account (the easy way) |
| Or your own keys | An AI key from [Anthropic](https://console.anthropic.com), [OpenAI](https://platform.openai.com) or [OpenRouter](https://openrouter.ai/keys), and an [ElevenLabs](https://try.elevenlabs.io/ejkty900l2wg)\* key with a voice |
| Headphones | Recommended, especially for hands-free |

\* Affiliate link: CognivexAI may earn a small commission if you sign up, at no cost to you.

## Set it up in 5 minutes

<p align="center"><a href="https://snart.cognivexai.eu/download/#setup-title"><img src="docs/images/setup-video.png" width="240" alt="Watch the 35-second setup video"></a><br><sub>The whole setup in 35 seconds (opens the video on snart.cognivexai.eu)</sub></p>

### 1. Install

1. Download **Snart-…-macOS-AppleSilicon.dmg** from the [latest release](https://github.com/Mugeshgithub/snart/releases/latest) or from [snart.cognivexai.eu](https://snart.cognivexai.eu).
2. Open it and drag **Snart** into **Applications**.
3. Open Snart from Applications. Snart isn't signed with an Apple developer certificate yet, so macOS will block it once:
   - Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to Snart.
   - Open Snart again and confirm.

Snart lives in the menu bar (the blue and orange rings). Click it to show or hide the bubble; right-click it for the menu.

### 2. Follow the setup window

Snart opens a short setup the first time. You can come back to it any time from the menu bar: right-click › **Setup**.

<table>
<tr>
<td width="50%"><img src="docs/images/setup-1.png" alt="Welcome"></td>
<td width="50%"><img src="docs/images/setup-2.png" alt="Let Snart hear the call"></td>
</tr>
<tr>
<td><b>Welcome.</b> Click <b>Set up Snart</b>.</td>
<td><b>Let Snart hear the call.</b> Allow <b>Your Mac's sound</b> (so it can hear the other side) and <b>Microphone</b> (so it can hear you). macOS asks once for each.</td>
</tr>
<tr>
<td><img src="docs/images/setup-3.png" alt="Your languages"></td>
<td><img src="docs/images/setup-4.png" alt="Your keys"></td>
</tr>
<tr>
<td><b>Your languages.</b> Pick what <b>you</b> speak and what <b>they</b> speak. Choose <b>Hold ⌥</b> or <b>Hands-free</b>.</td>
<td><b>Sign in or use your keys.</b> Sign in with your email for a Snart account, or pick Anthropic, OpenAI or OpenRouter and paste that key, then your <b>ElevenLabs API key</b> and the <b>Voice ID</b> of your clone (see below).</td>
</tr>
<tr>
<td><img src="docs/images/setup-5.png" alt="So they hear you"></td>
<td><img src="docs/images/setup-6.png" alt="You're set"></td>
</tr>
<tr>
<td><b>So they hear you.</b> Snart speaks into a virtual microphone called <b>BlackHole 2ch</b>. If it isn't installed yet, Snart installs it for you. Click <b>Try</b> to hear exactly what the other side will hear.</td>
<td><b>You're set.</b> Click <b>Open Snart</b>.</td>
</tr>
</table>

### Your own voice

- **With a Snart account (Pro):** Settings › Voice › record about a minute of yourself, agree, and Snart makes your clone. Delete it any time in the same place.
- **With your own keys:** make the clone at ElevenLabs and paste its Voice ID, as below.

### Where to find your ElevenLabs key and Voice ID

1. Sign in at [ElevenLabs](https://try.elevenlabs.io/ejkty900l2wg)\*.
2. **API key:** click your profile › **API Keys** › **Create API key**. It starts with `sk_`. Give it access to Text to Speech and Speech to Text.
3. **Your voice:** go to **Voices** › **Add a new voice** › **Instant Voice Clone** and record or upload about a minute of yourself talking.
4. **Voice ID:** open your new voice, click **⋯** › **Copy voice ID**.

You can change both later in **Settings › Voice**.

<p align="center"><img src="docs/images/settings-voice.png" width="560" alt="Settings, Voice page"></p>

## Using it on a call

1. **Start listening first.** Click the menu bar icon to show the bubble, then press **Start listening**.
2. **In your call app, set the microphone to BlackHole 2ch.**
   - **Zoom:** the ^ next to Mute › BlackHole 2ch.
   - **Google Meet / Teams in the browser:** ⋮ › Settings › Audio › Microphone › BlackHole 2ch.
   - **WhatsApp:** use [web.whatsapp.com](https://web.whatsapp.com) in Chrome and pick BlackHole 2ch there. The WhatsApp Mac app can't use a virtual microphone.
3. **Talk.**
   - **Hands-free mode (default):** just talk. Snart sends each sentence after a short pause; tap the right ⌥ key or the arrow in the bubble to send it at once. Use headphones, so it doesn't pick up the other side from your speakers.
   - **Hold ⌥ mode:** hold the right ⌥ key while you speak, let go when you're done.
   - **Type instead:** click the keyboard in the bubble and type a line; they hear it in their language, in your voice.
4. **Read them** in the bubble: their words in small grey, the translation in bold underneath.
5. **Pause** (❙❙) when you need a moment, without ending the call. **End** with ■: the transcript stays in the bubble, and the transcript and notes are saved.

### The bubble

| Button | What it does |
|---|---|
| **EN ⇄ FR** | Change either language, or swap them, during the call |
| 📝 | Show the notes of this meeting |
| ⚙ | Settings |
| 〰 / ⌥ | Switch between hands-free and hold-to-talk |
| ⌨ | Type a line instead of saying it |
| ❙❙ / ▶ | Pause and resume |
| ■ | End the meeting |

Drag the bubble's edge to make it smaller or larger.

**Past meetings:** right-click the menu bar icon › **Past meetings**. You can also import a recording there.

## Tips

- **Keep In-person mode off** (Settings › General) on online calls. It uses the microphone for the room, which pauses hands-free.
- **Try a sentence** (Settings › Voice) before an important call to check your voice and the delay.
- **Word list** (Settings › Word list): add names and terms that get misheard, like your company or product names.
- If the bubble says *"Didn't catch that in French: nothing sent"*, you spoke a different language than the one set for you. Nothing was sent to the call.

## Troubleshooting

| Problem | Fix |
|---|---|
| The other side hears your real voice, not the translation | Your call app's microphone isn't BlackHole 2ch. Change it in the call app. |
| The other side hears nothing | Start listening in Snart **before** the call, and check that your ElevenLabs key and Voice ID are saved (Settings › Voice). |
| No subtitles | Allow **Your Mac's sound** in System Settings › Privacy & Security › Screen & System Audio Recording, then restart Snart. |
| Hands-free does nothing | Turn off In-person mode in Settings › General, then stop and start listening. |
| "Snart can't be opened" | System Settings › Privacy & Security › **Open Anyway**. |

## Snart for Windows

The same Snart on Windows: the bubble, your own voice, notes and past meetings, in the same seven languages.

<p align="center"><img src="docs/images/windows-bubble.png" width="380" alt="The Snart bubble on Windows"></p>

### Install

1. Download **Snart-…-Windows-x64.exe** (most PCs) or **Snart-…-Windows-ARM64.exe** (ARM laptops such as Surface Pro X or Snapdragon PCs) from the [latest release](https://github.com/Mugeshgithub/snart/releases/latest).
2. Double-click it. Snart isn't signed yet, so Windows may say "Windows protected your PC": click **More info**, then **Run anyway**.
3. Click **Install**. No admin rights needed. Snart goes in the Start menu and in the taskbar corner.

<p align="center"><img src="docs/images/windows-install.png" width="480" alt="Installing Snart on Windows"></p>

### Set it up

1. Follow the setup: sign in with your email, or choose Anthropic, OpenAI or OpenRouter and paste that key, then your **ElevenLabs key** and **Voice ID** ([where to find them](#where-to-find-your-elevenlabs-key-and-voice-id)).
2. Open **Settings › Interpreting** and click **Install** next to VB-Cable. It's the free virtual microphone that carries your voice into the call; Windows asks you to confirm.
3. In **Settings › Language**, choose what you speak and what they speak.

<p align="center"><img src="docs/images/windows-interpreting.png" width="520" alt="Interpreting settings on Windows"></p>

### On a call

1. Start listening from the taskbar icon (or **Ctrl Alt L**). The bubble appears at the top right.
2. In Zoom, Meet, Teams or the browser, set the **microphone** to **CABLE Output (VB-Audio Virtual Cable)**.
3. Hold **Right Ctrl** while you speak, or click the switch at the bottom left of the bubble for **hands-free**.

**How it differs from the Mac:** Windows has no built-in speech recognition for these languages, so a service hears the other side. Subtitles come about **1.3 s** after they stop (about 1 s on the Mac). Your voice reaches the call about **1.8 s** after you stop talking.

## Build it yourself

You need the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/Mugeshgithub/snart.git
cd snart
RELEASE=1 scripts/build.sh      # builds build/Snart.app
scripts/test.sh                 # runs the tests
scripts/package.sh              # makes the .dmg installer in build/
```

Windows (built on a Mac with .NET 10: `windows/scripts/install-dotnet.sh` once):

```bash
cd windows
scripts/test.sh                 # runs the Windows engine's tests
RELEASE=1 scripts/build.sh      # makes Snart-<version>-Windows-x64.exe and -ARM64.exe in windows/build/
```

## Privacy

- Your sign-in and any keys are kept in files only your Mac user can read, never in logs or exports.
- Meetings and notes are saved in `~/Library/Application Support/Snart` on your computer, never on our server.
- English, French, Italian and German are heard on your Mac itself.
- **With a Snart account**, audio and text pass through Snart's server in the EU, which keeps none of it, to: Sarvam AI (hearing Tamil and Hindi), ElevenLabs (hearing Vietnamese and on Windows, and your voice) and Anthropic's Claude (translation and notes). The full list is in the [privacy policy](https://snart.cognivexai.eu/privacy/).
- **With your own keys**, they go straight to the services you set up, without our server.
- Google Translate gives quick first translations of short lines, straight from the app.

## What Snart changes from Cicada

Cicada is a full meeting assistant built around Chinese and English meetings. Snart keeps its engine and focuses it on one thing: a two-way conversation between people who don't share a language.

**From Cicada (kept as it is):** hearing your Mac's sound, on-device speech recognition, live subtitles, meeting notes and past meetings, the hold-to-talk and hands-free speaking path, the virtual microphone, word list and recording import.

**Changed or added in Snart:**

| | Cicada | Snart |
|---|---|---|
| Use case | Following and recording meetings | Talking both ways on a call, in your own voice |
| Languages | Chinese, English, Japanese, Korean, Spanish, French, German, Portuguese | 7: English, French, Italian, German, Vietnamese, Tamil and Hindi, any pair |
| Tamil and Hindi | Not supported | Heard by Sarvam AI (with a Snart account), Tamil and Tanglish spoken back the way people talk |
| Your voice | Built-in voices and a voice clone through Ling | Your ElevenLabs voice clone, or 6 natural voices |
| AI service | Ling and other providers | A Snart account (no keys), or Anthropic, OpenAI, OpenRouter or your own |
| Speech clean-up | No | Fillers, stutters and self-corrections tidied before translating |
| Delay when you speak | One translation service per sentence | Faster model for live lines, fastest translation wins, speech starts by phrase (about 1 to 1.5 s) |
| Look | Main window and settings | One small floating bubble, glass setup and settings |
| Wrong-language check | No | Nothing is sent if you spoke the wrong language |
| Calls | Meeting apps like Zoom and Tencent Meeting | Also WhatsApp Web, with a hint when the WhatsApp app can't be used |
| Interface | Chinese and English | English |
| Updates and sharing | Cicada's update server and share links | Snart's own updates from this repo's releases; sharing removed. Snart never contacts Cicada's servers |

## Credits

Snart is made by [CognivexAI](https://cognivexai.eu), inspired by and built on [Cicada](https://github.com/wquguru/cicada) by wquguru. Many thanks to the Cicada project. Cicada's code is used under the Apache License 2.0, and Snart is shared under the same license. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
