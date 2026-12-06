#!/usr/bin/env python3
import argparse
import datetime
import json
import os


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate SideStore/AltStore source.json")
    parser.add_argument("--repo", required=True, help="GitHub owner/repo (e.g. youssef-aitelourf/talkflow)")
    parser.add_argument("--version", required=True, help="Marketing version (e.g. 0.3.12)")
    parser.add_argument("--build", required=True, help="Build number (e.g. 12)")
    parser.add_argument("--ipa", required=True, help="Path to built TalkFlow.ipa")
    parser.add_argument("--notes", default="Améliorations et correctifs TalkFlow.", help="Release notes")
    parser.add_argument("--output", required=True, help="Output path for source.json")
    args = parser.parse_args()

    ipa_size = os.path.getsize(args.ipa)
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    base_url = f"https://github.com/{args.repo}/releases/download/latest"
    ipa_url = f"{base_url}/TalkFlow.ipa"
    icon_url = f"{base_url}/AppIcon.png"

    source = {
        "name": "TalkFlow",
        "identifier": "com.youssef.talkflow.source",
        "subtitle": "Dictée vocale intelligente bilingue FR/EN",
        "description": "Source officielle personnelle pour les mises à jour de TalkFlow sur SideStore.",
        "iconURL": icon_url,
        "tintColor": "#5E5CE6",
        "apps": [
            {
                "name": "TalkFlow",
                "bundleIdentifier": "com.youssef.talkflow",
                "developerName": "Youssef",
                "subtitle": "Dictée façon Wispr Flow (clavier AZERTY/QWERTY + FR/EN)",
                "localizedDescription": (
                    "Application de dictée intelligente avec clavier AZERTY/QWERTY complet, "
                    "auto-corrections rétroactives, gestion du franglais sans traduction, "
                    "dictionnaire personnel et snippets vocaux."
                ),
                "iconURL": icon_url,
                "tintColor": "#5E5CE6",
                "version": args.version,
                "versionDate": now_iso,
                "versionDescription": args.notes,
                "downloadURL": ipa_url,
                "size": ipa_size,
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {
                        "NSMicrophoneUsageDescription": (
                            "TalkFlow utilise le microphone pour enregistrer ta dictée vocale "
                            "et la transcrire en texte nettoyé."
                        )
                    },
                },
                "versions": [
                    {
                        "version": args.version,
                        "buildVersion": str(args.build),
                        "date": now_iso,
                        "localizedDescription": args.notes,
                        "downloadURL": ipa_url,
                        "size": ipa_size,
                        "minOSVersion": "17.0",
                    }
                ],
            }
        ],
        "news": [],
    }

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")

    print(f"Generated {args.output} (v{args.version} build {args.build}, {ipa_size} bytes)")


if __name__ == "__main__":
    main()
