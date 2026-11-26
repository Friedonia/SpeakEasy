#!/usr/bin/env python3
"""
Deterministic, 100% code-rendered promotional asset generator for SpeakEasy.
Produces:
  - 7 high-resolution (1920x1200) privacy-safe portfolio mockup PNGs
  - 1 smooth 13.0-second 1920x1080 @ 60fps MP4 animation via Playwright + ffmpeg

All copy, names, and records shown are 100% fictional showcase examples.
"""

import math
import os
import pathlib
import subprocess
import sys
from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROMO_DIR = pathlib.Path(__file__).resolve().parent
PHOTOS_DIR = PROMO_DIR / "output" / "photos"
VIDEO_PATH = PROMO_DIR / "output" / "speakeasy-promo.mp4"
MIC_SVG_PATH = ROOT / "Resources" / "AppIconMic.svg"


def load_mic_svg(color: str = "#FFFFFF", size: int = 44) -> str:
    raw = MIC_SVG_PATH.read_text(encoding="utf-8")
    raw = raw.replace('fill="#000000"', f'fill="{color}"')
    # Strip xml/doctype headers so it embeds cleanly in HTML5
    if "<svg" in raw:
        raw = raw[raw.index("<svg"):]
    raw = raw.replace('width="1566.000000pt" height="1566.000000pt"', f'width="{size}" height="{size}"')
    return raw


MIC_WHITE_44 = load_mic_svg("#FFFFFF", 44)
MIC_WHITE_64 = load_mic_svg("#FFFFFF", 64)
MIC_WHITE_26 = load_mic_svg("#FFFFFF", 26)
MIC_DARK_24 = load_mic_svg("#1C1410", 24)


SHARED_CSS = """
* { box-sizing: border-box; margin: 0; padding: 0; }
body {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Helvetica Neue", sans-serif;
  background: #0B0D12;
  color: #F4F5F8;
  overflow: hidden;
  -webkit-font-smoothing: antialiased;
}
.canvas {
  width: 1920px;
  height: 1200px;
  position: relative;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
  padding: 64px 80px;
  background:
    radial-gradient(900px 600px at 82% 18%, rgba(235, 98, 8, 0.16), transparent 65%),
    radial-gradient(800px 550px at 14% 86%, rgba(255, 136, 40, 0.09), transparent 60%),
    linear-gradient(155deg, #0D1017 0%, #090B10 100%);
}
.topbar {
  display: flex;
  justify-content: space-between;
  align-items: center;
  z-index: 5;
}
.brand-pill {
  display: inline-flex;
  align-items: center;
  gap: 14px;
  padding: 10px 20px 10px 12px;
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.06);
  border: 1px solid rgba(255, 255, 255, 0.12);
  backdrop-filter: blur(20px);
}
.brand-icon-badge {
  width: 38px;
  height: 38px;
  border-radius: 10px;
  background: linear-gradient(135deg, #EB6308, #C43D03);
  display: flex;
  align-items: center;
  justify-content: center;
  box-shadow: 0 6px 18px rgba(235, 99, 8, 0.4);
}
.brand-name { font-size: 20px; font-weight: 700; letter-spacing: -0.02em; }
.chip {
  font-size: 14px;
  font-weight: 600;
  padding: 8px 16px;
  border-radius: 999px;
  background: rgba(235, 99, 8, 0.14);
  border: 1px solid rgba(235, 99, 8, 0.35);
  color: #FF8C3B;
  letter-spacing: 0.01em;
}
.hero-headline {
  font-size: 62px;
  font-weight: 800;
  line-height: 1.08;
  letter-spacing: -0.03em;
}
.accent {
  background: linear-gradient(135deg, #FF9642, #EB5E08);
  -webkit-background-clip: text;
  -webkit-text-fill-color: transparent;
}
.subtitle {
  font-size: 23px;
  color: rgba(244, 245, 248, 0.68);
  line-height: 1.45;
  margin-top: 16px;
  max-width: 700px;
}
.mac-window {
  background: rgba(22, 25, 34, 0.88);
  border: 1px solid rgba(255, 255, 255, 0.13);
  border-radius: 22px;
  box-shadow: 0 40px 90px rgba(0, 0, 0, 0.65), inset 0 1px 0 rgba(255,255,255,0.09);
  overflow: hidden;
  backdrop-filter: blur(30px);
}
.mac-titlebar {
  height: 46px;
  background: rgba(255, 255, 255, 0.03);
  border-bottom: 1px solid rgba(255, 255, 255, 0.08);
  display: flex;
  align-items: center;
  padding: 0 20px;
  gap: 10px;
}
.dot { width: 13px; height: 13px; border-radius: 50%; }
.dot-r { background: #FF5F56; }
.dot-y { background: #FFBD2E; }
.dot-g { background: #27C93F; }
.win-title { margin-left: 14px; font-size: 14px; font-weight: 600; color: rgba(255,255,255,0.65); }

/* Exact SpeakEasy 2-button burnt-orange Widget */
.se-widget {
  width: 312px;
  height: 240px;
  border-radius: 54px;
  background: linear-gradient(145deg, #EB6308 0%, #C73F03 100%);
  padding: 20px;
  display: flex;
  gap: 16px;
  position: relative;
  box-shadow:
    0 32px 65px rgba(235, 98, 8, 0.35),
    0 14px 28px rgba(0, 0, 0, 0.55),
    inset 0 2px 2px rgba(255, 255, 255, 0.34);
}
.se-widget-glow {
  position: absolute;
  inset: -14px;
  border-radius: 66px;
  background: conic-gradient(from 40deg, rgba(255,168,76,0.95), rgba(255,95,20,0.08) 45%, rgba(255,190,105,0.9) 75%, rgba(255,95,20,0.08));
  filter: blur(12px);
  z-index: -1;
}
.se-tile {
  flex: 1;
  border-radius: 36px;
  background: rgba(255, 255, 255, 0.14);
  border: 1.5px solid rgba(255, 255, 255, 0.28);
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 10px;
  color: #FFFFFF;
}
.se-tile.active {
  background: rgba(255, 255, 255, 0.25);
  border-color: rgba(255, 255, 255, 0.65);
}
.se-tile-label {
  font-size: 16px;
  font-weight: 700;
  letter-spacing: 0.01em;
}
.footer-bar {
  display: flex;
  justify-content: space-between;
  align-items: center;
  color: rgba(244, 245, 248, 0.46);
  font-size: 15px;
  font-weight: 500;
}
"""


def wrap_doc(body_html: str, extra_css: str = "") -> str:
    return f"""<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<style>
{SHARED_CSS}
{extra_css}
</style>
</head>
<body>
{body_html}
</body>
</html>"""


def photo_01_hero() -> str:
    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy</span>
    </div>
    <span class="chip">macOS Menüleiste · iOS Companion · 100% Lokal</span>
  </div>

  <div style="display:flex; align-items:center; justify-content:space-between; gap:70px; margin:auto 0;">
    <div style="flex:1.15;">
      <div class="chip" style="display:inline-block; margin-bottom:24px;">Offline Gemma 4 Audio Engine</div>
      <h1 class="hero-headline">Schreiben ist vorbei.<br><span class="accent">Die Zukunft spricht.</span></h1>
      <p class="subtitle">
        Ein minimalistischer Zwei-Tasten-Workflow für Mac und iPhone: Sprechen, sauber ohne Füllwörter transkribieren lassen, einfügen – komplett privat ohne Cloud.
      </p>
      <div style="display:flex; gap:18px; margin-top:38px;">
        <div style="padding:14px 22px; border-radius:14px; background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.11);">
          <div style="font-size:13px; color:rgba(255,255,255,0.52);">Hotkey Diktat</div>
          <div style="font-size:20px; font-weight:700; margin-top:4px;">⌥ ⌘ I</div>
        </div>
        <div style="padding:14px 22px; border-radius:14px; background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.11);">
          <div style="font-size:13px; color:rgba(255,255,255,0.52);">Smart-Copy</div>
          <div style="font-size:20px; font-weight:700; margin-top:4px;">⌃ ⌘ C</div>
        </div>
        <div style="padding:14px 22px; border-radius:14px; background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.11);">
          <div style="font-size:13px; color:rgba(255,255,255,0.52);">Audio-Modell</div>
          <div style="font-size:20px; font-weight:700; margin-top:4px; color:#FF9442;">Gemma 4 E2B</div>
        </div>
      </div>
    </div>

    <div style="flex:0.85; display:flex; align-items:center; justify-content:center; position:relative;">
      <div style="position:relative; transform:scale(1.38) rotate(-3deg);">
        <div class="se-widget-glow"></div>
        <div class="se-widget">
          <div class="se-tile active">
            {MIC_WHITE_64}
            <div class="se-tile-label">Sprechen</div>
          </div>
          <div class="se-tile">
            <svg width="52" height="52" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <rect x="9" y="9" width="13" height="13" rx="3"></rect>
              <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path>
            </svg>
            <div class="se-tile-label">Kopieren</div>
          </div>
        </div>
      </div>
    </div>
  </div>

  <div class="footer-bar">
    <span>SpeakEasy Showcase · Synthetische Demodaten</span>
    <span>macOS 15+ & iOS 18+ · Native Swift / SwiftUI</span>
  </div>
</div>
""")


def photo_02_magic_paste() -> str:
    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy · Zero-Friction Workflow</span>
    </div>
    <span class="chip">Sprechen → Bereinigen → Einfügen</span>
  </div>

  <div style="margin:auto 0;">
    <h2 style="font-size:44px; font-weight:800; letter-spacing:-0.03em; margin-bottom:34px;">
      Vom Gedanken direkt in jeden Chat & Editor – <span class="accent">ohne Füllwörter.</span>
    </h2>

    <div style="display:grid; grid-template-columns:1fr 1.1fr 1.35fr; gap:28px; align-items:stretch;">
      <!-- Card 1: Voice -->
      <div class="mac-window" style="padding:32px; display:flex; flex-direction:column; justify-content:space-between;">
        <div>
          <div class="chip" style="display:inline-block; margin-bottom:18px;">1. Einsprechen</div>
          <div style="font-size:24px; font-weight:700;">Natürliche Sprache</div>
          <p style="font-size:16px; color:rgba(255,255,255,0.6); margin-top:10px; line-height:1.5;">
            „Ähm ja okay, wir treffen uns morgen um fünfzehnhundert Zwanzig im Labor vier für den Chlorsilikat-Test…“
          </p>
        </div>
        <div style="display:flex; align-items:center; gap:7px; height:64px; margin-top:26px;">
          {"".join(f'<div style="flex:1; height:{h}px; border-radius:4px; background:linear-gradient(180deg,#FF9B4B,#EB5E08);"></div>' for h in [18,34,52,28,60,44,24,56,48,22,42,30])}
        </div>
      </div>

      <!-- Card 2: Cleaning + Sparkle Copy -->
      <div class="mac-window" style="padding:32px; display:flex; flex-direction:column; justify-content:space-between; border-color:rgba(235,99,8,0.45);">
        <div>
          <div class="chip" style="display:inline-block; margin-bottom:18px;">2. KI-Bereinigung</div>
          <div style="font-size:24px; font-weight:700;">Sauberer Text + Auto-Copy</div>
          <div style="margin-top:16px; padding:18px; border-radius:14px; background:rgba(235,99,8,0.1); border:1px solid rgba(235,99,8,0.3); font-size:17px; line-height:1.5;">
            „Wir treffen uns morgen um <strong>1520</strong> Uhr im Labor 4 für den Chlorsilikat-Test.“
          </div>
        </div>
        <div style="display:flex; align-items:center; justify-content:space-between; margin-top:22px; padding:14px 18px; border-radius:14px; background:rgba(46,204,113,0.14); border:1px solid rgba(46,204,113,0.35);">
          <span style="font-weight:700; color:#52E58E;">✓ In Zwischenablage</span>
          <span style="font-size:14px; color:rgba(255,255,255,0.65);">Auto-Unload nach 90s</span>
        </div>
      </div>

      <!-- Card 3: AI Prompt Result -->
      <div class="mac-window" style="display:flex; flex-direction:column;">
        <div class="mac-titlebar">
          <div class="dot dot-r"></div><div class="dot dot-y"></div><div class="dot dot-g"></div>
          <span class="win-title">KI-Assistent · Direkt per ⌘V eingefügt</span>
        </div>
        <div style="padding:26px; display:flex; flex-direction:column; gap:16px; flex:1; justify-content:space-between;">
          <div style="align-self:flex-end; max-width:90%; background:#232836; border:1px solid rgba(255,255,255,0.1); padding:14px 18px; border-radius:16px; font-size:16px; line-height:1.45;">
            <span style="color:#FF9442; font-weight:700;">⌘V</span> Schreiben ist vorbei – die Zukunft spricht und hört. Erstelle Checkliste & Termin für Labor 4.
          </div>
          <div style="background:rgba(255,255,255,0.04); border:1px solid rgba(255,255,255,0.09); padding:18px; border-radius:16px; font-size:15.5px; line-height:1.55;">
            <div style="color:#FF9442; font-weight:700; margin-bottom:8px;">✦ Strukturiertes Ergebnis</div>
            <div>• <strong>Termin:</strong> Morgen, Labor 4</div>
            <div>• <strong>Material:</strong> Reagenzien & Schutzbrille bereitstellen</div>
            <div>• <strong>Status:</strong> Automatisch in SpeakEasy Verlauf archiviert</div>
          </div>
        </div>
      </div>
    </div>
  </div>

  <div class="footer-bar">
    <span>Echtzeit-Füllwort- & Zahlenbereinigung („15 220“ → „15220“)</span>
    <span>0 KB Cloud-Traffic</span>
  </div>
</div>
""")


def photo_03_dashboard() -> str:
    cards = [
        ("Labor", "Katalysator-Testreihe #4", "Heizplatte auf 140 °C, Drehzahl 800/min. Farbumschlag nach 12 Minuten protokolliert.", "vor 14 Min · 02:18"),
        ("Meeting", "Sprint-Planung Q4", "API-Latenz halbiert. Dr. Maya Lin übernimmt Sensor-Kalibrierung bis Donnerstag 15 Uhr.", "Heute 14:20 · 04:05"),
        ("Vorlesung", "Quantenchemie Kapitel 5", "Zusammenhang zwischen Wellenfunktion, Orbitalüberlapp und Bindungsenergie hergeleitet.", "Heute 10:15 · 42:10"),
        ("Ideen", "Neues UX-Konzept Sidebar", "Karten nach Projekten filtern und Bild-Anhänge per Drag & Drop zusammenführen.", "Gestern · 00:48"),
    ]
    cards_html = ""
    for cat, title, body, meta in cards:
        cards_html += f"""
        <div style="padding:20px 22px; border-radius:16px; background:rgba(255,255,255,0.045); border:1px solid rgba(255,255,255,0.09);">
          <div style="display:flex; justify-content:space-between; align-items:center; margin-bottom:10px;">
            <span style="font-size:12px; font-weight:700; padding:4px 10px; border-radius:999px; background:rgba(235,99,8,0.18); color:#FF9442;">{cat}</span>
            <span style="font-size:12px; color:rgba(255,255,255,0.45);">{meta}</span>
          </div>
          <div style="font-size:19px; font-weight:700; margin-bottom:6px;">{title}</div>
          <div style="font-size:14.5px; color:rgba(255,255,255,0.68); line-height:1.45;">{body}</div>
        </div>
        """

    tabs = ["Verlauf", "Personen", "Meetings & Vorlesungen", "Wörterbuch", "Ideen", "Kalender", "Tagesberichte"]
    tabs_html = "".join(
        f'<div style="padding:9px 15px; border-radius:10px; font-size:13.5px; font-weight:600; {"background:linear-gradient(135deg,#EB6308,#C43D03); color:#fff;" if i==0 else "color:rgba(255,255,255,0.62); background:rgba(255,255,255,0.04);"}">{t}</div>'
        for i, t in enumerate(tabs)
    )

    return wrap_doc(f"""
<div class="canvas" style="perspective:1600px;">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy · Wissens-Dashboard</span>
    </div>
    <span class="chip">Automatische Kategorisierung · Pure Menüleisten-App</span>
  </div>

  <div style="display:flex; gap:52px; align-items:center; margin:auto 0;">
    <div style="width:430px;">
      <h2 style="font-size:46px; font-weight:800; letter-spacing:-0.03em; line-height:1.1;">
        Alles gesprochen.<br><span class="accent">Automatisch sortiert.</span>
      </h2>
      <p class="subtitle" style="font-size:19px;">
        Jedes Diktat landet strukturiert im lokalen Verlauf: Kategorien, Tagesberichte, Kalendertermine und semantische Ideensuche – alles bleibt privat auf deinem Mac.
      </p>
    </div>

    <div class="mac-window" style="flex:1; transform:rotateY(-8deg) rotateX(3deg); box-shadow:0 50px 100px rgba(0,0,0,0.75);">
      <div class="mac-titlebar">
        <div class="dot dot-r"></div><div class="dot dot-y"></div><div class="dot dot-g"></div>
        <span class="win-title">SpeakEasy – Records & Verlauf</span>
      </div>
      <div style="padding:24px;">
        <div style="display:flex; gap:8px; flex-wrap:wrap; margin-bottom:22px;">{tabs_html}</div>
        <div style="display:grid; grid-template-columns:1fr 1fr; gap:16px;">{cards_html}</div>
      </div>
    </div>
  </div>

  <div class="footer-bar">
    <span>Synthetische Demo-Einträge · Keine echten Nutzerdaten</span>
    <span>7 integrierte Produktivitäts-Tabs</span>
  </div>
</div>
""")


def photo_04_memory_crm() -> str:
    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy · Langzeitgedächtnis</span>
    </div>
    <span class="chip">Personen-Kartei · Wörterbuch · 30-Tage-Verdichtung</span>
  </div>

  <div style="margin:auto 0;">
    <h2 style="font-size:44px; font-weight:800; letter-spacing:-0.03em; margin-bottom:32px;">
      Lernt deinen Jargon, deine Projekte & <span class="accent">deine Kontakte mit.</span>
    </h2>

    <div style="display:grid; grid-template-columns:1fr 1fr 1fr; gap:26px;">
      <div class="mac-window" style="padding:28px;">
        <div class="chip" style="display:inline-block; margin-bottom:14px;">Personen-Kartei</div>
        <div style="font-size:24px; font-weight:700;">Dr. Maya Lin</div>
        <div style="font-size:14px; color:#FF9442; margin-top:4px;">Aliasse: Maya, M. Lin · Laborleitung</div>
        <div style="margin-top:18px; display:flex; flex-direction:column; gap:10px; font-size:15px; color:rgba(255,255,255,0.75);">
          <div style="padding:12px; border-radius:12px; background:rgba(255,255,255,0.04);">• Freigabe für Versuchsreihe B14 erteilt</div>
          <div style="padding:12px; border-radius:12px; background:rgba(255,255,255,0.04);">• Review-Termin am Donnerstag 15:00 Uhr</div>
        </div>
      </div>

      <div class="mac-window" style="padding:28px;">
        <div class="chip" style="display:inline-block; margin-bottom:14px;">Labor & Vorlesungen</div>
        <div style="font-size:24px; font-weight:700;">30-Tage Auto-Summary</div>
        <div style="font-size:14px; color:rgba(255,255,255,0.55); margin-top:4px;">Verdichtet ungenutzte Protokolle kompakt</div>
        <div style="margin-top:18px; padding:16px; border-radius:14px; background:rgba(235,99,8,0.1); border:1px solid rgba(235,99,8,0.28); font-size:15px; line-height:1.5;">
          <strong>Kernpunkte Vorlesung #12:</strong><br>
          1. Thermodynamisches Gleichgewicht<br>
          2. Aktivierungsenergie & Katalysator<br>
          3. Klausur-Schwerpunkt: Reaktionskinetik
        </div>
      </div>

      <div class="mac-window" style="padding:28px;">
        <div class="chip" style="display:inline-block; margin-bottom:14px;">Eigenes Wörterbuch</div>
        <div style="font-size:24px; font-weight:700;">Adaptiver Jargon</div>
        <div style="font-size:14px; color:rgba(255,255,255,0.55); margin-top:4px;">Lernt aus jeder Text-Korrektur</div>
        <div style="margin-top:18px; display:flex; flex-wrap:wrap; gap:10px;">
          {"".join(f'<span style="padding:8px 14px; border-radius:999px; background:rgba(255,255,255,0.07); border:1px solid rgba(255,255,255,0.12); font-size:14px; font-weight:600;">{w}</span>' for w in ["Spektroskopie","Chlorsilikat","Homebase","Processing","Widget","Reagenzglas","Bonjour-Sync","Gemma 4"])}
        </div>
      </div>
    </div>
  </div>

  <div class="footer-bar">
    <span>Lokal gespeicherte JSON-Strukturen · Kein externes Tracking</span>
    <span>Stand-Alone ohne Internetverbindung</span>
  </div>
</div>
""")


def photo_05_iphone_companion() -> str:
    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy iOS · Minimalist Companion</span>
    </div>
    <span class="chip">Live Activity · Pause/Resume · Shared Clipboard</span>
  </div>

  <div style="display:flex; align-items:center; justify-content:space-between; gap:60px; margin:auto 0;">
    <div style="flex:0.95;">
      <h2 style="font-size:50px; font-weight:800; letter-spacing:-0.03em; line-height:1.08;">
        Kabelloses Mikrofon.<br><span class="accent">Sperrbildschirm-Steuerung.</span>
      </h2>
      <p class="subtitle" style="font-size:19.5px;">
        Eine Berührung startet das Diktat oder mehrstündige Labor-Protokolle mit Pause-Funktion. Steuere laufende Aufnahmen direkt auf dem Sperrbildschirm über die orange Live Activity.
      </p>
      <div style="margin-top:28px; display:flex; flex-direction:column; gap:12px; font-size:17px;">
        <div>• <strong>Akku-optimiert:</strong> Keine iPhone-KI-Dauerlast – Auswertung läuft auf dem Mac</div>
        <div>• <strong>Speicher-schonend:</strong> Audiodateien werden nach Transkription gelöscht</div>
        <div>• <strong>1-Tap Clipboard:</strong> Letztes Diktat sofort synchronisiert</div>
      </div>
    </div>

    <!-- Two iPhone Frames -->
    <div style="display:flex; gap:36px; align-items:center;">
      <!-- Left iPhone: App -->
      <div style="width:330px; height:670px; border-radius:52px; background:#141720; border:6px solid #2A2F3D; padding:24px; display:flex; flex-direction:column; justify-content:space-between; box-shadow:0 35px 80px rgba(0,0,0,0.7);">
        <div style="display:flex; justify-content:space-between; align-items:center;">
          <span style="font-weight:800; font-size:22px;">SpeakEasy</span>
          <span style="font-size:12px; padding:4px 10px; border-radius:999px; background:rgba(46,204,113,0.16); color:#52E58E;">● MacBook</span>
        </div>
        <div style="display:flex; flex-direction:column; align-items:center; gap:20px;">
          <div style="width:200px; height:200px; border-radius:50%; background:radial-gradient(circle, rgba(235,99,8,0.28), transparent 70%); display:flex; align-items:center; justify-content:center;">
            <div style="width:146px; height:146px; border-radius:50%; background:linear-gradient(145deg,#EB6308,#C43D03); display:flex; align-items:center; justify-content:center; box-shadow:0 16px 38px rgba(235,99,8,0.45);">
              {MIC_WHITE_44}
            </div>
          </div>
          <div style="font-size:16px; font-weight:700; color:#FF9442;">Läuft…</div>
        </div>
        <div style="padding:12px 14px; border-radius:14px; background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.1);">
          <div style="font-size:11px; font-weight:700; color:rgba(255,255,255,0.5);">Clipboard</div>
          <div style="font-size:13.5px; margin-top:3px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">Schreiben ist vorbei – die Zukunft spricht.</div>
        </div>
      </div>

      <!-- Right iPhone: Lock Screen Live Activity & Dual Widget -->
      <div style="width:330px; height:670px; border-radius:52px; background:linear-gradient(175deg,#101420,#090B10); border:6px solid #2A2F3D; padding:24px; display:flex; flex-direction:column; justify-content:space-between; box-shadow:0 35px 80px rgba(0,0,0,0.7);">
        <div style="text-align:center; margin-top:16px;">
          <div style="font-size:56px; font-weight:700; letter-spacing:-0.03em;">14:26</div>
          <div style="font-size:14px; color:rgba(255,255,255,0.6);">Donnerstag, 26. November</div>
        </div>

        <!-- Orange/Black Inverted Live Activity -->
        <div style="background:#E65C05; border-radius:24px; padding:14px 16px; display:flex; align-items:center; justify-content:space-between; box-shadow:0 16px 34px rgba(230,92,5,0.35);">
          <div style="display:flex; align-items:center; gap:10px;">
            <div style="width:36px; height:36px; border-radius:50%; background:#000; display:flex; align-items:center; justify-content:center;">
              {MIC_WHITE_26}
            </div>
            <div>
              <div style="font-size:14px; font-weight:800; color:#fff;">Schnelldiktat</div>
              <div style="font-size:11.5px; color:#fff; font-weight:600;">Aufnahme läuft · 00:42</div>
            </div>
          </div>
          <div style="display:flex; gap:6px;">
            <div style="width:28px; height:28px; border-radius:50%; background:#000; color:#fff; display:flex; align-items:center; justify-content:center; font-size:11px; font-weight:700;">❐</div>
            <div style="width:28px; height:28px; border-radius:50%; background:#000; color:#fff; display:flex; align-items:center; justify-content:center; font-size:10px;">■</div>
          </div>
        </div>

        <!-- Home Screen Dual Widget Preview -->
        <div style="background:linear-gradient(145deg,#EB6308,#C73F03); border-radius:26px; padding:12px; height:128px; display:flex; gap:10px;">
          <div style="flex:1; border-radius:18px; background:rgba(255,255,255,0.16); display:flex; align-items:center; justify-content:center;">{MIC_WHITE_44}</div>
          <div style="flex:1; border-radius:18px; background:rgba(255,255,255,0.16); display:flex; align-items:center; justify-content:center;">
            <svg width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <path d="M9 3h6"></path>
              <path d="M10 3v6.5L5.2 18.2A2 2 0 0 0 7 21h10a2 2 0 0 0 1.8-2.8L14 9.5V3"></path>
              <path d="M7.5 15h9"></path>
            </svg>
          </div>
        </div>
      </div>
    </div>
  </div>

  <div class="footer-bar">
    <span>ActivityKit Live Activity + Control Center Controls</span>
    <span>Minimalistisches UI · Hoher Kontrast</span>
  </div>
</div>
""")


def photo_06_architecture() -> str:
    nodes = [
        ("1. iPhone Audio-Capture", "24 kbps Mono AAC · .record Session · 0 % KI-Last unterwegs", "#FF9442"),
        ("2. Bonjour / P2P Wi-Fi", "Lokaler TCP/HTTP-Sync (_speakeasy._tcp) · On-Demand P2P Fallback", "#FFB168"),
        ("3. Mac Gemma 4 Engine", "Lokale Ollama-Auswertung · Stille-Trimm · Jargon & Kategorien", "#EB5E08"),
        ("4. Auto-Purge & Text", "Alle .m4a-Dateien gelöscht · Nur sauberer Text & Bericht bleiben", "#52E58E"),
    ]
    nodes_html = ""
    for title, desc, color in nodes:
        nodes_html += f"""
        <div class="mac-window" style="padding:30px; flex:1; border-top:4px solid {color}; display:flex; flex-direction:column; justify-content:space-between;">
          <div style="font-size:24px; font-weight:800; color:{color}; margin-bottom:14px;">{title}</div>
          <div style="font-size:17px; color:rgba(255,255,255,0.75); line-height:1.5;">{desc}</div>
        </div>
        """

    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy · Mac-First Systemarchitektur</span>
    </div>
    <span class="chip">Energy & Storage Engineered</span>
  </div>

  <div style="margin:auto 0;">
    <h2 style="font-size:48px; font-weight:800; letter-spacing:-0.03em; margin-bottom:20px;">
      Schwere KI gehört auf den Mac.<br><span class="accent">Nicht auf deinen iPhone-Akku.</span>
    </h2>
    <p class="subtitle" style="margin-bottom:44px;">
      Das iPhone nimmt extrem sparsam auf und löscht jede Audiodatei unmittelbar nach Übergabe. Die komplette Intelligenz läuft lokal auf Apple Silicon.
    </p>

    <div style="display:flex; gap:24px; align-items:stretch;">
      {nodes_html}
    </div>
  </div>

  <div class="footer-bar">
    <span>Keine Cloud-APIs · Kein Abo · Keine laufenden Hintergrund-Scanner</span>
    <span>90s Ollama Auto-Unload für 0 GB Idle-RAM</span>
  </div>
</div>
""")


def photo_07_specs_bento() -> str:
    specs = [
        ("100% Lokal", "Gemma 4 E2B via Ollama direkt auf Apple Silicon – kein Byte verlässt dein Netzwerk."),
        ("Pure Menüleiste", "LSUIElement Accessory-Modus: Kein Dock-Icon, sofort bereit per ⌥⌘I und ⌃⌘C."),
        ("Drag & Drop + Foto", "Zieh Bilder oder AirDrop-Memos auf das orange Feld – Text & Bild werden kombiniert kopiert."),
        ("Füllwort- & Zahlenfilter", "Entfernt ‚ähm‘, ‚ja okay‘ und fügt getrennte Ziffern nahtlos zusammen."),
        ("Pause im Labor", "Saubere Unterbrechung während Pausen direkt über App oder Sperrbildschirm."),
        ("Audio-Auto-Delete", "Alle .m4a-Zwischendateien werden nach der Transkription automatisch entfernt."),
    ]
    grid = "".join(
        f'''<div class="mac-window" style="padding:28px;">
          <div style="font-size:22px; font-weight:800; color:#FF9442; margin-bottom:10px;">{t}</div>
          <div style="font-size:16px; color:rgba(255,255,255,0.72); line-height:1.5;">{d}</div>
        </div>'''
        for t, d in specs
    )
    return wrap_doc(f"""
<div class="canvas">
  <div class="topbar">
    <div class="brand-pill">
      <div class="brand-icon-badge">{MIC_WHITE_26}</div>
      <span class="brand-name">SpeakEasy · Feature-Übersicht</span>
    </div>
    <span class="chip">Portfolio Overview</span>
  </div>

  <div style="margin:auto 0;">
    <h2 style="font-size:48px; font-weight:800; letter-spacing:-0.03em; margin-bottom:34px;">
      Built for Speed, <span class="accent">Privacy & Zero Friction.</span>
    </h2>
    <div style="display:grid; grid-template-columns:1fr 1fr 1fr; gap:24px;">{grid}</div>
  </div>

  <div class="footer-bar">
    <span>Swift 6 · SwiftUI · AppIntents · ActivityKit · Network.framework · Ollama</span>
    <span>Friedonia / SpeakEasy</span>
  </div>
</div>
""")


VIDEO_HTML = f"""<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<style>
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
body {{
  width: 1920px;
  height: 1080px;
  overflow: hidden;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", sans-serif;
  background: #080A0F;
  color: #F5F7FA;
  -webkit-font-smoothing: antialiased;
}}
.stage {{
  width: 1920px;
  height: 1080px;
  position: relative;
  perspective: 1500px;
  background:
    radial-gradient(960px 640px at 78% 22%, rgba(235, 98, 8, 0.16), transparent 65%),
    radial-gradient(840px 580px at 20% 80%, rgba(255, 140, 50, 0.10), transparent 65%),
    linear-gradient(150deg, #0E1119 0%, #07090D 100%);
}}
.scene {{
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  transform-style: preserve-3d;
  will-change: transform, opacity;
}}
.widget-box {{
  width: 340px;
  height: 260px;
  border-radius: 58px;
  background: linear-gradient(145deg, #EB6308 0%, #C73F03 100%);
  padding: 22px;
  display: flex;
  gap: 18px;
  position: relative;
  box-shadow: 0 36px 80px rgba(235, 98, 8, 0.35), 0 14px 32px rgba(0, 0, 0, 0.6), inset 0 2px 2px rgba(255,255,255,0.34);
}}
.orbit-glow {{
  position: absolute;
  inset: -14px;
  border-radius: 70px;
  background: conic-gradient(from 0deg, rgba(255, 200, 120, 0.98), rgba(235, 98, 8, 0.06) 45%, rgba(255, 140, 45, 0.92) 78%, rgba(235, 98, 8, 0.06));
  filter: blur(11px);
  z-index: -1;
  opacity: 0;
}}
.tile {{
  flex: 1;
  border-radius: 38px;
  background: rgba(255, 255, 255, 0.14);
  border: 1.5px solid rgba(255, 255, 255, 0.28);
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 12px;
  color: #fff;
}}
.tile-lbl {{ font-size: 18px; font-weight: 700; }}
.cursor {{
  position: absolute;
  width: 34px;
  height: 34px;
  z-index: 90;
  pointer-events: none;
  filter: drop-shadow(0 6px 12px rgba(0,0,0,0.65));
}}
.toast {{
  position: absolute;
  top: 72px;
  left: 50%;
  transform: translateX(-50%);
  padding: 12px 24px;
  border-radius: 999px;
  background: rgba(255,255,255,0.08);
  border: 1px solid rgba(255,255,255,0.16);
  font-size: 20px;
  font-weight: 600;
  backdrop-filter: blur(16px);
  z-index: 60;
}}
.chat-win {{
  width: 1120px;
  height: 670px;
  border-radius: 26px;
  background: rgba(20, 24, 33, 0.94);
  border: 1px solid rgba(255,255,255,0.14);
  box-shadow: 0 50px 110px rgba(0,0,0,0.75);
  overflow: hidden;
  display: flex;
  flex-direction: column;
}}
.dash-win {{
  width: 1320px;
  height: 760px;
  border-radius: 26px;
  background: rgba(18, 22, 31, 0.96);
  border: 1px solid rgba(255,255,255,0.16);
  box-shadow: 0 60px 120px rgba(0,0,0,0.85);
  overflow: hidden;
  display: flex;
  flex-direction: column;
}}
.bar {{
  height: 48px;
  background: rgba(255,255,255,0.035);
  border-bottom: 1px solid rgba(255,255,255,0.08);
  display: flex;
  align-items: center;
  padding: 0 20px;
  gap: 10px;
}}
.dot {{ width: 13px; height: 13px; border-radius: 50%; }}
</style>
</head>
<body>
<div class="stage">
  <div id="topToast" class="toast">SpeakEasy · 100 % Lokal auf Mac & iPhone</div>

  <!-- SCENE 1: Widget Hover, Pulse, Orbit Load, Sparkle Copy -->
  <div id="sceneWidget" class="scene">
    <div style="display:flex; flex-direction:column; align-items:center; gap:34px;">
      <div id="widgetWrapper" style="position:relative;">
        <div id="orbitGlow" class="orbit-glow"></div>
        <div class="widget-box">
          <div id="voiceTile" class="tile">
            <div id="micWrap">{MIC_WHITE_64}</div>
            <div id="voiceLbl" class="tile-lbl">Sprechen</div>
          </div>
          <div id="copyTile" class="tile">
            <svg width="52" height="52" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <rect x="9" y="9" width="13" height="13" rx="3"></rect>
              <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path>
            </svg>
            <div id="copyLbl" class="tile-lbl">Kopieren</div>
          </div>
        </div>
        <!-- Sparkle dots -->
        <div id="sparkleRing" style="position:absolute; right:40px; top:20px; opacity:0; font-size:32px; color:#52E58E; font-weight:800;">✦ Kopiert ✓</div>
      </div>

      <div id="liveTranscriptPill" style="padding:18px 32px; border-radius:20px; background:rgba(255,255,255,0.06); border:1px solid rgba(255,255,255,0.12); font-size:28px; font-weight:600; opacity:0; max-width:960px; text-align:center;">
        „Schreiben ist vorbei – die Zukunft spricht und hört.“
      </div>
    </div>
  </div>

  <!-- SCENE 2: AI Chat Paste & Response -->
  <div id="sceneChat" class="scene" style="opacity:0;">
    <div id="chatWin" class="chat-win">
      <div class="bar">
        <div class="dot" style="background:#FF5F56"></div>
        <div class="dot" style="background:#FFBD2E"></div>
        <div class="dot" style="background:#27C93F"></div>
        <span style="margin-left:12px; font-size:15px; color:rgba(255,255,255,0.62); font-weight:600;">KI-Chat · Direkt eingefügt (⌘V)</span>
      </div>
      <div style="padding:40px; flex:1; display:flex; flex-direction:column; justify-content:space-between;">
        <div style="display:flex; flex-direction:column; gap:24px;">
          <div id="chatUserMsg" style="align-self:flex-end; max-width:82%; padding:20px 26px; border-radius:20px; background:#232838; border:1px solid rgba(235,99,8,0.4); font-size:24px; line-height:1.4; opacity:0;">
            <span style="color:#FF9442; font-weight:800;">⌘V</span> „Schreiben ist vorbei – die Zukunft spricht und hört. Erstelle daraus ein Projekt-Update & Labor-Protokoll.“
          </div>
          <div id="chatAIMsg" style="max-width:86%; padding:26px 30px; border-radius:22px; background:rgba(255,255,255,0.045); border:1px solid rgba(255,255,255,0.1); font-size:21px; line-height:1.6; opacity:0;">
            <div style="color:#FF9442; font-weight:800; font-size:23px; margin-bottom:10px;">✦ KI-Antwort generiert</div>
            <div id="aiLine1" style="opacity:0;">• <strong>Zusammenfassung:</strong> Sprach-First Workflow auf Mac & iPhone einsatzbereit</div>
            <div id="aiLine2" style="opacity:0;">• <strong>Status:</strong> 100 % offline über lokales Gemma 4 Sprachmodell</div>
            <div id="aiLine3" style="opacity:0;">• <strong>Nächster Schritt:</strong> Automatisch in Notizen & Laborberichte archiviert ✓</div>
          </div>
        </div>
        <div style="height:56px; border-radius:16px; background:rgba(255,255,255,0.05); border:1px solid rgba(255,255,255,0.1); display:flex; align-items:center; padding:0 20px; justify-content:space-between; color:rgba(255,255,255,0.5); font-size:18px;">
          <span id="inputBarText">Bereit zum Einfügen…</span>
          <span style="padding:7px 16px; border-radius:10px; background:#EB6308; color:#fff; font-weight:700; font-size:15px;">Senden ↑</span>
        </div>
      </div>
    </div>
  </div>

  <!-- SCENE 3: 3D Tilt Dashboard Reveal (Synthetic Data Only) -->
  <div id="sceneDash" class="scene" style="opacity:0;">
    <div id="dashWin" class="dash-win">
      <div class="bar">
        <div class="dot" style="background:#FF5F56"></div>
        <div class="dot" style="background:#FFBD2E"></div>
        <div class="dot" style="background:#27C93F"></div>
        <span style="margin-left:12px; font-size:15px; color:rgba(255,255,255,0.65); font-weight:600;">SpeakEasy Dashboard · Verlauf, Labor, Personen & Wörterbuch</span>
      </div>
      <div style="padding:32px; display:grid; grid-template-columns:1.25fr 1fr; gap:26px; flex:1;">
        <div style="display:flex; flex-direction:column; gap:16px;">
          <div style="padding:22px; border-radius:18px; background:rgba(235,99,8,0.12); border:1px solid rgba(235,99,8,0.35);">
            <div style="font-size:14px; font-weight:700; color:#FF9442; margin-bottom:6px;">[Labor] Synthese-Testreihe B14</div>
            <div style="font-size:21px; font-weight:700; margin-bottom:6px;">Katalysator-Reaktion stabilisiert</div>
            <div style="font-size:16px; color:rgba(255,255,255,0.72);">Temperatur auf 140 °C justiert, Drehzahl 800/min. Protokoll automatisch formatiert.</div>
          </div>
          <div style="padding:22px; border-radius:18px; background:rgba(255,255,255,0.045); border:1px solid rgba(255,255,255,0.09);">
            <div style="font-size:14px; font-weight:700; color:#52E58E; margin-bottom:6px;">[Meeting] Architektur-Sync</div>
            <div style="font-size:21px; font-weight:700; margin-bottom:6px;">Dr. Maya Lin · Review Donnerstag</div>
            <div style="font-size:16px; color:rgba(255,255,255,0.72);">Bonjour-Sync & 30-Tage Archivverdichtung erfolgreich getestet.</div>
          </div>
          <div style="padding:22px; border-radius:18px; background:rgba(255,255,255,0.045); border:1px solid rgba(255,255,255,0.09);">
            <div style="font-size:14px; font-weight:700; color:#69B4FF; margin-bottom:6px;">[Vorlesung] Quantenchemie II</div>
            <div style="font-size:21px; font-weight:700; margin-bottom:6px;">Kernpunkte automatisiert</div>
            <div style="font-size:16px; color:rgba(255,255,255,0.72);">Wellenfunktion & Bindungsenergie mit Fachbegriffen aus dem Wörterbuch.</div>
          </div>
        </div>

        <div style="display:flex; flex-direction:column; justify-content:space-between; padding:26px; border-radius:20px; background:rgba(255,255,255,0.04); border:1px solid rgba(255,255,255,0.09);">
          <div>
            <div style="font-size:16px; font-weight:700; color:#FF9442; margin-bottom:14px;">Companion · Sperrbildschirm</div>
            <div style="background:#E65C05; border-radius:22px; padding:16px 18px; display:flex; align-items:center; justify-content:space-between; margin-bottom:22px;">
              <div style="display:flex; align-items:center; gap:12px;">
                <div style="width:38px; height:38px; border-radius:50%; background:#000; display:flex; align-items:center; justify-content:center;">{MIC_WHITE_26}</div>
                <div>
                  <div style="font-size:16px; font-weight:800; color:#fff;">Schnelldiktat</div>
                  <div style="font-size:13px; color:#fff;">Aufnahme läuft · 00:18</div>
                </div>
              </div>
              <div style="display:flex; gap:8px;">
                <div style="width:30px; height:30px; border-radius:50%; background:#000; color:#fff; display:flex; align-items:center; justify-content:center; font-size:12px;">❐</div>
                <div style="width:30px; height:30px; border-radius:50%; background:#000; color:#fff; display:flex; align-items:center; justify-content:center; font-size:11px;">■</div>
              </div>
            </div>
            <div style="font-size:18px; font-weight:700; margin-bottom:8px;">100 % Lokal & Privat</div>
            <div style="font-size:15.5px; color:rgba(255,255,255,0.65); line-height:1.5;">
              Audiodateien werden direkt nach dem Transkribieren gelöscht. Nur dein sauberer Text bleibt erhalten.
            </div>
          </div>
          <div style="padding:14px 18px; border-radius:14px; background:rgba(46,204,113,0.14); border:1px solid rgba(46,204,113,0.32); color:#52E58E; font-weight:700; font-size:16px;">
            ✓ Alle Demo-Daten synthetisch & lokal
          </div>
        </div>
      </div>
    </div>
  </div>

  <!-- SCENE 4: End Brand Card -->
  <div id="sceneEnd" class="scene" style="opacity:0; flex-direction:column; gap:24px;">
    <div style="width:128px; height:128px; border-radius:32px; background:linear-gradient(145deg,#EB6308,#C43D03); display:flex; align-items:center; justify-content:center; box-shadow:0 28px 60px rgba(235,99,8,0.45);">
      {MIC_WHITE_64}
    </div>
    <div style="font-size:66px; font-weight:800; letter-spacing:-0.03em; text-align:center;">
      Schreiben ist vorbei.<br><span style="color:#FF9442;">Die Zukunft spricht und hört.</span>
    </div>
    <div style="font-size:24px; color:rgba(255,255,255,0.62); font-weight:600;">
      SpeakEasy · Offline Voice Engine für macOS & iOS
    </div>
  </div>

  <!-- Animated macOS Pointer -->
  <svg id="cursor" class="cursor" viewBox="0 0 24 24" style="left:1320px; top:820px;">
    <path d="M4 2 L4 19 L8.8 14.8 L12.2 21.5 L15.1 20 L11.7 13.3 L17.6 13.3 Z" fill="#FFFFFF" stroke="#000000" stroke-width="1.6" stroke-linejoin="round"/>
  </svg>
</div>

<script>
function clamp(v, a, b) {{ return Math.max(a, Math.min(b, v)); }}
function lerp(a, b, t) {{ return a + (b - a) * clamp(t, 0, 1); }}
function easeInOut(t) {{ t = clamp(t, 0, 1); return t < 0.5 ? 2*t*t : 1 - Math.pow(-2*t + 2, 2)/2; }}

window.seek = function(t) {{
  const sceneWidget = document.getElementById('sceneWidget');
  const sceneChat   = document.getElementById('sceneChat');
  const sceneDash   = document.getElementById('sceneDash');
  const sceneEnd    = document.getElementById('sceneEnd');
  const cursor      = document.getElementById('cursor');
  const voiceTile   = document.getElementById('voiceTile');
  const copyTile    = document.getElementById('copyTile');
  const orbitGlow   = document.getElementById('orbitGlow');
  const voiceLbl    = document.getElementById('voiceLbl');
  const copyLbl     = document.getElementById('copyLbl');
  const sparkle     = document.getElementById('sparkleRing');
  const pill        = document.getElementById('liveTranscriptPill');
  const toast       = document.getElementById('topToast');
  const chatWin     = document.getElementById('chatWin');
  const dashWin     = document.getElementById('dashWin');

  // Reset defaults
  voiceTile.style.transform = 'translateY(0px) scale(1)';
  voiceTile.style.background = 'rgba(255,255,255,0.14)';
  copyTile.style.background  = 'rgba(255,255,255,0.14)';
  orbitGlow.style.opacity = '0';
  sparkle.style.opacity = '0';
  pill.style.opacity = '0';
  cursor.style.opacity = '1';

  // Phase 1: 0.0 -> 5.8s Widget scene
  if (t < 5.8) {{
    sceneWidget.style.opacity = t > 5.3 ? lerp(1, 0, (t - 5.3)/0.5) : 1;
    sceneChat.style.opacity = t > 5.3 ? lerp(0, 1, (t - 5.3)/0.5) : 0;
    sceneDash.style.opacity = 0;
    sceneEnd.style.opacity = 0;

    // Cursor moves onto Voice tile (0.0 -> 0.8s)
    if (t < 0.85) {{
      const p = easeInOut(t / 0.85);
      cursor.style.left = lerp(1280, 872, p) + 'px';
      cursor.style.top  = lerp(780, 505, p) + 'px';
      toast.textContent = '1. Klick auf Mikrofon (ohne Cloud)';
    }} else if (t < 2.2) {{
      // Voice tile moves up and down ("bewegt sich auf und ab") while listening
      cursor.style.left = '872px';
      cursor.style.top  = '505px';
      const bob = Math.sin((t - 0.85) * 11.0) * 9.0;
      const pulse = 1.0 + Math.sin((t - 0.85) * 11.0) * 0.04;
      voiceTile.style.transform = `translateY(${{bob}}px) scale(${{pulse}})`;
      voiceTile.style.background = 'rgba(255,255,255,0.28)';
      voiceLbl.textContent = 'Hört zu…';
      toast.textContent = '2. Sprache wird aufgenommen…';
    }} else if (t < 3.9) {{
      // Short loading ("kurz laden") + orbiting orange glow
      const p = (t - 2.2) / 1.7;
      voiceLbl.textContent = 'Lädt…';
      orbitGlow.style.opacity = String(0.95);
      orbitGlow.style.transform = `rotate(${{p * 420}}deg)`;
      cursor.style.left = lerp(872, 1036, easeInOut(clamp((t - 3.0)/0.7, 0, 1))) + 'px';
      cursor.style.top  = lerp(505, 505, 0.5) + 'px';
      pill.style.opacity = String(easeInOut(clamp((t - 3.1)/0.6, 0, 1)));
      toast.textContent = '3. Gemma 4 bereinigt Text lokal…';
    }} else {{
      // Click Copy tile + Sparkle burst
      voiceLbl.textContent = 'Sprechen';
      cursor.style.left = '1036px';
      cursor.style.top  = '505px';
      copyTile.style.background = 'rgba(82,229,142,0.34)';
      copyLbl.textContent = 'Kopiert ✓';
      const sp = clamp((t - 4.0) / 0.6, 0, 1);
      sparkle.style.opacity = String(sp);
      sparkle.style.transform = `translateY(${{-sp * 16}}px)`;
      pill.style.opacity = '1';
      toast.textContent = '4. Direkt ins Clipboard kopiert';
    }}
  }}
  // Phase 2: 5.8 -> 9.0s Paste into AI Chat & AI action
  else if (t < 9.0) {{
    sceneWidget.style.opacity = 0;
    sceneDash.style.opacity = 0;
    sceneEnd.style.opacity = 0;
    sceneChat.style.opacity = t > 8.4 ? lerp(1, 0, (t - 8.4)/0.6) : 1;

    // 3D sway back right at the end (8.2 -> 9.0s)
    const tiltOut = clamp((t - 8.2) / 0.8, 0, 1);
    const rotY = lerp(0, -24, easeInOut(tiltOut));
    const transZ = lerp(0, -320, easeInOut(tiltOut));
    chatWin.style.transform = `translateZ(${{transZ}}px) rotateY(${{rotY}}deg) rotateX(${{tiltOut * 8}}deg)`;

    cursor.style.left = lerp(1036, 1340, easeInOut(clamp((t - 5.8)/0.6, 0, 1))) + 'px';
    cursor.style.top  = lerp(505, 760, easeInOut(clamp((t - 5.8)/0.6, 0, 1))) + 'px';
    if (t > 6.5) cursor.style.opacity = '0';

    document.getElementById('inputBarText').textContent = t < 6.4 ? '⌘V Schreiben ist vorbei – die Zukunft spricht und hört…' : 'Gesendet ✓';
    document.getElementById('chatUserMsg').style.opacity = String(easeInOut(clamp((t - 6.1)/0.35, 0, 1)));
    document.getElementById('chatAIMsg').style.opacity   = String(easeInOut(clamp((t - 6.7)/0.35, 0, 1)));
    document.getElementById('aiLine1').style.opacity     = String(easeInOut(clamp((t - 6.95)/0.25, 0, 1)));
    document.getElementById('aiLine2').style.opacity     = String(easeInOut(clamp((t - 7.3)/0.25, 0, 1)));
    document.getElementById('aiLine3').style.opacity     = String(easeInOut(clamp((t - 7.65)/0.25, 0, 1)));
    toast.textContent = '5. Einfügen (⌘V) & direkte KI-Aktion';
  }}
  // Phase 3: 9.0 -> 11.7s Dramatic 3D tilt forward/back Dashboard Showcase ("nach hinten sackt & nach vorne wagt")
  else if (t < 11.7) {{
    sceneWidget.style.opacity = 0;
    sceneChat.style.opacity = 0;
    cursor.style.opacity = '0';
    sceneDash.style.opacity = t > 11.2 ? lerp(1, 0, (t - 11.2)/0.5) : easeInOut(clamp((t - 9.0)/0.45, 0, 1));
    sceneEnd.style.opacity  = t > 11.2 ? lerp(0, 1, (t - 11.2)/0.5) : 0;

    // Back-and-forth 3D swing: starts tilted back, swings forward, rocks slightly right
    const p = (t - 9.0) / 2.7;
    const swing = Math.sin(p * Math.PI * 1.4) * 14;
    const zPush = p < 0.35 ? lerp(-260, 40, easeInOut(p/0.35)) : lerp(40, -50, (p-0.35)/0.65);
    dashWin.style.transform = `translateZ(${{zPush}}px) rotateY(${{-swing}}deg) rotateX(${{Math.cos(p*Math.PI)*5}}deg)`;
    toast.textContent = '6. Notizen, Laborberichte & iPhone im Überblick';
  }}
  // Phase 4: 11.7 -> 13.0s Final Brand Card
  else {{
    sceneWidget.style.opacity = 0;
    sceneChat.style.opacity = 0;
    sceneDash.style.opacity = 0;
    sceneEnd.style.opacity = 1;
    cursor.style.opacity = '0';
    toast.style.opacity = '0';
  }}
}};
</script>
</body>
</html>"""


def main():
    PHOTOS_DIR.mkdir(parents=True, exist_ok=True)
    VIDEO_PATH.parent.mkdir(parents=True, exist_ok=True)

    photo_builders = [
        ("01_hero_widget_mac.png", photo_01_hero),
        ("02_magic_paste_workflow.png", photo_02_magic_paste),
        ("03_records_history_mockup.png", photo_03_dashboard),
        ("04_sessions_crm_jargon.png", photo_04_memory_crm),
        ("05_iphone_shazam_and_lockscreen.png", photo_05_iphone_companion),
        ("06_mac_first_architecture.png", photo_06_architecture),
        ("07_privacy_speed_specs.png", photo_07_specs_bento),
    ]

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)

        # 1. Render 7 high-res portfolio mockup PNGs (1920x1200)
        page = browser.new_page(viewport={"width": 1920, "height": 1200}, device_scale_factor=1)
        for filename, builder in photo_builders:
            page.set_content(builder(), wait_until="load")
            out_path = PHOTOS_DIR / filename
            page.screenshot(path=str(out_path))
            print(f"PHOTO_SAVED: {out_path}")
        page.close()

        # 2. Render 13.0-second 1920x1080 @ 60fps MP4 via Playwright -> ffmpeg pipe
        fps = 60
        duration_sec = 13.0
        total_frames = int(fps * duration_sec)
        vpage = browser.new_page(viewport={"width": 1920, "height": 1080}, device_scale_factor=1)
        vpage.set_content(VIDEO_HTML, wait_until="load")

        ffmpeg_cmd = [
            "ffmpeg", "-y",
            "-f", "image2pipe",
            "-vcodec", "png",
            "-r", str(fps),
            "-i", "-",
            "-c:v", "libx264",
            "-pix_fmt", "yuv420p",
            "-preset", "medium",
            "-crf", "18",
            "-movflags", "+faststart",
            str(VIDEO_PATH),
        ]
        proc = subprocess.Popen(ffmpeg_cmd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        assert proc.stdin is not None
        for idx in range(total_frames):
            t = idx / fps
            vpage.evaluate(f"window.seek({t:.4f})")
            png_bytes = vpage.screenshot(type="png")
            proc.stdin.write(png_bytes)
        proc.stdin.close()
        stderr_bytes = proc.stderr.read() if proc.stderr else b""
        ret = proc.wait()
        if ret != 0:
            print("FFMPEG ERROR:", stderr_bytes.decode("utf-8", errors="replace"), file=sys.stderr)
            sys.exit(ret)
        print(f"VIDEO_SAVED: {VIDEO_PATH} ({total_frames} frames @ {fps}fps = {duration_sec}s)")
        vpage.close()
        browser.close()


if __name__ == "__main__":
    main()
