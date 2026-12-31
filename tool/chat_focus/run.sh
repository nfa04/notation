#!/bin/bash
# Tests whether the assistant follows the conversation, with a real model and your own key. Only a made-up note is sent.
#   tool/chat_focus/run.sh               asks for the service (and for the key, when none is saved for it)
#   tool/chat_focus/run.sh save-key      asks for a service and its key once and keeps the key in ~/.config/notation-test, which only
#                                        you can read (one key for each service)
#   tool/chat_focus/run.sh forget-key    deletes all saved keys again
#   SERVICE=2 RUNS=3 tool/chat_focus/run.sh       without asking for the service, every question three times
#   ONLY=web-named,edit-that tool/chat_focus/run.sh       only these questions
set -euo pipefail
cd "$(dirname "$0")/../.."
command -v flutter >/dev/null || export PATH="$HOME/flutter/bin:$PATH"
keys="$HOME/.config/notation-test"

choose() {
  if [ -z "${SERVICE:-}" ]; then
    echo "Which service?  1) Groq  2) OpenRouter  3) OpenAI  4) Ollama (ollama.com)  5) another address  6) Google AI Studio (Gemini)"
    read -rp "> " SERVICE
  fi
  usual=
  case "$SERVICE" in
    1) FOCUS_URL=https://api.groq.com/openai/v1; usual=openai/gpt-oss-120b; saved="$keys/key" ;;
    2) FOCUS_URL=https://openrouter.ai/api/v1; usual=openai/gpt-oss-120b; saved="$keys/key-openrouter" ;;
    3) FOCUS_URL=https://api.openai.com/v1; saved="$keys/key-openai" ;;
    4) FOCUS_URL=https://ollama.com/v1; usual=gpt-oss:120b; saved="$keys/key-ollama" ;;
    5) [ -n "${FOCUS_URL:-}" ] || read -rp "Address, up to /v1: " FOCUS_URL
       saved="$keys/key-$(printf %s "$FOCUS_URL" | sed -E 's#^https?://##; s#/.*##; s#[^A-Za-z0-9.-]#_#g')" ;;
    6) FOCUS_URL=https://generativelanguage.googleapis.com/v1beta/openai; saved="$keys/key-gemini" ;;
    *) echo "Please answer with a number from 1 to 6."; exit 1 ;;
  esac
}

case "${1:-}" in
  save-key)
    choose
    read -rsp "API key (nothing shows while you paste): " key || true; echo
    [ -n "$key" ] || { echo "No key was given."; exit 1; }
    mkdir -p "$keys"; chmod 700 "$keys"
    (umask 077; printf %s "$key" > "$saved"); chmod 600 "$saved"
    echo "Saved for $FOCUS_URL. From now on that key is not asked for."; exit ;;
  forget-key) rm -f "$keys"/key "$keys"/key-*; echo "The saved keys are deleted."; exit ;;
esac

if [ "${FOCUS_DRY:-}" != 1 ]; then
  choose
  if [ -z "${FOCUS_MODEL:-}" ]; then
    # (a service that was named beforehand is not asked about)
    [ -n "$usual" ] && [ -s "$saved" ] || read -rp "Model, exactly as in the app's settings${usual:+ (Enter: $usual)}: " FOCUS_MODEL
    FOCUS_MODEL="${FOCUS_MODEL:-$usual}"
  fi
  # (Groq allows few words a minute on its free plan: one question at a time)
  case "$FOCUS_URL" in *groq*) export FOCUS_PARALLEL="${FOCUS_PARALLEL:-1}" ;; esac
  if [ -s "$saved" ]; then
    FOCUS_KEY=$(<"$saved"); echo "Using the saved key for $FOCUS_URL, model $FOCUS_MODEL"
  else
    read -rsp "API key (nothing shows while you paste): " FOCUS_KEY || true; echo
  fi
  [ -n "$FOCUS_MODEL" ] && [ -n "$FOCUS_KEY" ] || { echo "A model and a key are needed."; exit 1; }
  export FOCUS_URL FOCUS_MODEL FOCUS_KEY
fi

out="$HOME/notation-chat-test"; mkdir -p "$out"
export FOCUS_OUT="$out/$(date +%Y%m%d-%H%M%S)-$$.json" FOCUS_RUNS="${RUNS:-1}" FOCUS_ONLY="${ONLY:-}"
code=0; flutter test --no-pub --reporter expanded "${FOCUS_TEST:-tool/chat_focus/focus_test.dart}" || code=$?
[ -s "$FOCUS_OUT" ] && echo "Details (without the key): $FOCUS_OUT"
exit $code
