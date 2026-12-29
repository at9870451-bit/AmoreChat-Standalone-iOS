#!/usr/bin/env python3
"""Host-side shim: extract the Codable VoiceClip value type from VoiceMessage.swift
into scripts/ (outside the Xcode sources) so macOS selfcheck can compile ChatMessage
without UIKit/AVAudioSession code or duplicate symbols in the iOS app target."""
import pathlib

root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "AmoreChat/Core/VoiceMessage.swift").read_text()
start = src.index("struct VoiceClip:")
end = src.index("\nenum VoiceMessageStore", start)
block = src[start:end].strip()
(root / "scripts/VoiceClipSelfCheck.swift").write_text(
    "import Foundation\n\n" + block + "\n"
)
