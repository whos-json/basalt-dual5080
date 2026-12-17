"""Where a request comes from and what it asks: the caller's identity and a task hint for the console's slots.

The handler collects this once per request (the User-Agent, the session headers it already reads, the body's own
`user` / `metadata.user_id` field, and the newest user message's text); the service puts it on the request's status
and the console draws it under the slot's header.  Bounded and one-line only: it is a label, not a transcript - the
monitor page (/api-monitor) keeps each request's full input and output."""
from __future__ import annotations

import re

TASK_CHARS = 140          # the task hint's cap, one line
NAME_CHARS = 64           # the app name's and the user field's cap
SESSION_CHARS = 80        # the session id's cap

# Session headers that name their app.  The handler reads them for admission (SESSION_HEADERS); here the name they
# carry decides the app label, ahead of any User-Agent, because a client's SDK often reports a generic runtime.
APP_HEADERS = (("x-opencode-session-id", "opencode"), ("x-opencode-session", "opencode"),
               ("x-claude-code-session-id", "claude-code"), ("x-grok-conv-id", "grok"),
               ("x-grok-session-id", "grok"))

UA_PRODUCT = re.compile(r"([A-Za-z][\w.+-]*)\s*/")


def _clip(value, limit=NAME_CHARS) -> str:
    """One bounded line of a value."""
    return " ".join(str(value).split())[:limit]


def app_of(headers) -> str | None:
    """The client app's name: the app a session header names, else the User-Agent's product token, else None."""
    get = getattr(headers, "get", None)
    if get is None:
        return None
    for header, app in APP_HEADERS:
        if (get(header) or "").strip():
            return app
    ua = (get("User-Agent") or "").strip()
    if not ua:
        return None
    product = UA_PRODUCT.match(ua)
    return _clip(product.group(1)) if product else _clip(ua.split("(")[0].strip())


def _user_of(req) -> str | None:
    """The body's own account of its caller: OpenAI's `user`, Anthropic's `metadata.user_id`."""
    if not isinstance(req, dict):
        return None
    user = req.get("user")
    if isinstance(user, str) and user.strip():
        return user.strip()
    metadata = req.get("metadata")
    if isinstance(metadata, dict):
        user_id = metadata.get("user_id")
        if isinstance(user_id, str) and user_id.strip():
            return user_id.strip()
    return None


def _content_text(content) -> str:
    """A message's content as text: a string, or its text blocks joined (image and tool blocks carry no text)."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(b["text"] for b in content
                        if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str))
    return ""


def task_hint(req) -> str | None:
    """What this request asks, as one bounded line: the newest user message's text (the turn being answered now),
    a Responses `input`, or a raw prompt.  None when the body names no text (a token list, an empty turn)."""
    if not isinstance(req, dict):
        return None
    messages = req.get("messages")
    if isinstance(messages, list):
        for message in reversed(messages):
            if isinstance(message, dict) and message.get("role") in ("user", "human"):
                text = _clip(_content_text(message.get("content")), TASK_CHARS)
                if text:
                    return text
    items = req.get("input")
    if isinstance(items, str):
        text = _clip(items, TASK_CHARS)
        if text:
            return text
    if isinstance(items, list):
        for item in reversed(items):
            if isinstance(item, dict) and item.get("role") in ("user", "human"):
                text = _clip(_content_text(item.get("content")), TASK_CHARS)
                if text:
                    return text
    prompt = req.get("prompt")
    if isinstance(prompt, str):
        text = _clip(prompt, TASK_CHARS)
        if text:
            return text
    return None


def client_info(headers, req, session=None) -> dict:
    """Who sent this request and what it asks: {"app", "session", "task"}, the ones it names.  `headers` is the
    request's header mapping, `req` its parsed body (anything), `session` its conversation id."""
    info = {}
    caller = app_of(headers) or _user_of(req)
    if caller:
        info["app"] = _clip(caller)
    if isinstance(session, str) and session.strip():
        info["session"] = _clip(session, SESSION_CHARS)
    task = task_hint(req)
    if task:
        info["task"] = task
    return info