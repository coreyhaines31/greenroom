#!/usr/bin/env python3
"""Ask an AI model which microphone sounds better, from a Green Room mic test.

This script is separate from the Green Room app, and the app never runs it. Green Room keeps
mic tests on your Mac. This script UPLOADS AUDIO: it sends a test's level-matched clips, which
are recordings of your voice, and the test's prompt to Google (Gemini API) or OpenAI, with your
own API key and under that provider's terms for API data. It sends nothing until you run it.

    GEMINI_API_KEY=... Scripts/ask-ai-mic-compare.py                 # the newest test
    OPENAI_API_KEY=... Scripts/ask-ai-mic-compare.py 20261210T031502Z
    Scripts/ask-ai-mic-compare.py latest --provider openai --model gpt-audio-1.5

The test is `latest`, a name from `greenroom mic-test list`, or the path of a test's folder.
With both keys set, Gemini is used unless you pass --provider.

Standard library only. The requests follow the providers' documentation as of December 2026:
  Gemini: POST /v1beta/interactions, clips inline as {"type": "audio", "data", "mime_type"}
          https://ai.google.dev/gemini-api/docs/audio
  OpenAI: POST /v1/chat/completions, clips as {"type": "input_audio"} parts
          https://developers.openai.com/api/docs/guides/audio-chat-completions
Model names change often. If the default is refused, pass a current one with --model.

When this was written it had only been run against a stand-in server, never a real API.
"""
import argparse
import base64
import json
import os
import pathlib
import sys
import urllib.error
import urllib.request

TESTS = pathlib.Path.home() / "Library/Application Support/Green Room/Mic Tests"
GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta/interactions"
OPENAI_URL = "https://api.openai.com/v1/chat/completions"
MODELS = {"gemini": "gemini-3.8-flash", "openai": "gpt-audio-1.5"}
KEYS = {"gemini": "GEMINI_API_KEY", "openai": "OPENAI_API_KEY"}
NAMES = {"gemini": "Google's Gemini API", "openai": "OpenAI's API"}
# Gemini takes inline audio only while the whole request stays under 20 MB.
GEMINI_MAX_BYTES = 20 * 1024 * 1024
# The prompt describes two files per microphone; only one of each is sent.
ATTACHED = ("\n\nOnly the level-matched files are attached, each right after a line with its file name. "
            "The as-recorded files are not attached, so use the measurements for noise and recording level.")


def stop(message):
    sys.exit("ask-ai-mic-compare: " + message)


def read_session(folder):
    try:
        return json.loads((folder / "session.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def find_test(name):
    """The folder of the test and its session."""
    given = pathlib.Path(name).expanduser()
    if name != "latest":
        folder = given if given.is_dir() else TESTS / given.name
        session = read_session(folder)
        if session is None:
            stop(f"no readable mic test at {folder}. Run `greenroom mic-test list` to see them.")
        return folder, session
    found = []
    for folder in TESTS.iterdir() if TESTS.is_dir() else []:
        session = read_session(folder) if folder.is_dir() else None
        if session is not None:
            found.append((str(session.get("recordedAt", "")), folder.name, folder, session))
    if not found:
        stop(f"no mic tests in {TESTS}. Record one with `greenroom mic-test record`.")
    _, _, folder, session = max(found, key=lambda item: item[:2])
    return folder, session


def read_clips(folder, session):
    """Each clip's level-matched file: its name and its bytes."""
    clips = []
    for clip in session.get("clips", []):
        # Only the last part of the name is used, so an edited session can't point outside its folder.
        file = folder / pathlib.Path(str(clip.get("matchedFile", ""))).name
        try:
            clips.append((file.name, file.read_bytes()))
        except OSError:
            stop(f"can't read {file}.")
    if not clips:
        stop(f"the test in {folder} has no clips.")
    return clips


def gemini_request(key, model, prompt, clips):
    parts = [{"type": "text", "text": prompt}]
    for name, data in clips:
        parts.append({"type": "text", "text": f"File: {name}"})
        parts.append({"type": "audio", "data": base64.b64encode(data).decode("ascii"), "mime_type": "audio/wav"})
    # store: false asks Google not to keep the request and answer for later retrieval.
    body = {"model": model, "input": parts, "store": False}
    return GEMINI_URL, {"x-goog-api-key": key}, body


def gemini_answer(reply):
    texts = []
    for step in reply.get("steps") or []:
        if step.get("type") == "model_output":
            texts += [part.get("text", "") for part in step.get("content") or [] if part.get("type") == "text"]
    return "\n".join(text for text in texts if text)


def openai_request(key, model, prompt, clips):
    parts = [{"type": "text", "text": prompt}]
    for name, data in clips:
        parts.append({"type": "text", "text": f"File: {name}"})
        parts.append({"type": "input_audio",
                      "input_audio": {"data": base64.b64encode(data).decode("ascii"), "format": "wav"}})
    # Audio goes in and only text comes back. store: false keeps it out of OpenAI's evals and distillation.
    body = {"model": model, "modalities": ["text"], "store": False,
            "messages": [{"role": "user", "content": parts}]}
    return OPENAI_URL, {"Authorization": f"Bearer {key}"}, body


def openai_answer(reply):
    choices = reply.get("choices") or [{}]
    message = choices[0].get("message") or {}
    return message.get("content") or (message.get("audio") or {}).get("transcript") or ""


def send(url, headers, body):
    data = json.dumps(body).encode("utf-8")
    request = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json", **headers})
    try:
        with urllib.request.urlopen(request, timeout=300) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        text = error.read().decode("utf-8", "replace")
        try:
            detail = json.loads(text)["error"]["message"]
        except (ValueError, KeyError, TypeError):
            detail = text[:500]
        stop(f"the provider refused the request (HTTP {error.code}): {detail}")
    except (urllib.error.URLError, TimeoutError, ValueError) as error:
        stop(f"couldn't get an answer: {error}")


def main(arguments=None):
    parser = argparse.ArgumentParser(
        description="Uploads a Green Room mic test's level-matched clips and prompt to Gemini or OpenAI, "
                    "and prints which microphone the model prefers.")
    parser.add_argument("test", nargs="?", default="latest", help="latest (the default), a test's name, or its folder")
    parser.add_argument("--provider", choices=sorted(MODELS), help="defaults to whichever API key is set")
    parser.add_argument("--model", help="defaults to {gemini} for Gemini and {openai} for OpenAI".format(**MODELS))
    options = parser.parse_args(arguments)

    provider = options.provider or next((name for name in ("gemini", "openai") if os.environ.get(KEYS[name])), None)
    if provider is None:
        stop("set GEMINI_API_KEY or OPENAI_API_KEY first.")
    key = os.environ.get(KEYS[provider])
    if not key:
        stop(f"set {KEYS[provider]} first.")
    model = options.model or MODELS[provider]

    folder, session = find_test(options.test)
    clips = read_clips(folder, session)
    try:
        prompt = (folder / "ai-prompt.md").read_text(encoding="utf-8")
    except OSError:
        stop(f"can't read ai-prompt.md in {folder}.")
    build, answer = (gemini_request, gemini_answer) if provider == "gemini" else (openai_request, openai_answer)
    url, headers, body = build(key, model, prompt.rstrip() + ATTACHED, clips)

    size = len(json.dumps(body))
    if provider == "gemini" and size > GEMINI_MAX_BYTES:
        stop(f"the clips come to {size / 1e6:.0f} MB and Gemini takes 20 MB in one request. "
             "Record a shorter test or fewer microphones.")
    print(f"Uploading {len(clips)} clips ({size / 1e6:.1f} MB) from {folder} to {NAMES[provider]} ({model})…",
          file=sys.stderr)
    reply = send(url, headers, body)
    verdict = answer(reply)
    if not verdict:
        status = reply.get("status") or (reply.get("choices") or [{}])[0].get("finish_reason")
        stop(f"the model returned no text (status: {status}).")
    print(verdict)


if __name__ == "__main__":
    main()
