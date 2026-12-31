#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
python3 -IB - <<'PY'
import asyncio, base64, hashlib, importlib.util, json, os, subprocess, sys
from types import SimpleNamespace as Obj
from unittest.mock import patch

path = "hooks/tg-approve/__init__.py"
spec = importlib.util.spec_from_file_location("tg", path)
tg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tg)
tg.ADDRESS += f"-test-{os.getpid()}"
tg.TIMEOUT = 2
event = dict(hook_event_name="PermissionRequest", session_id="demo", cwd="/work",
             permission_mode="default", tool_name="Bash", tool_input={"command":"make test"})
def denied(ev):
    try:
        tg.prompt(ev)
    except ValueError:
        return True
    return False
bypass = dict(event, permission_mode="bypassPermissions")
for cmd in ("cd work && rm file", "r''m -rf .", "r\\m -rf .", "r\\\nm -rf .",
            "r$''m -rf .", "$'rm' -rf .", 'r"m" -rf .', "\\rm -rf .",
            "$'\\x72\\x6d' -rf .", "r$'\\x6d' -rf .", "$'\\162\\155' -rf .",
            "$'\\u0072\\u006d' -rf .", "echo '$'; \\rm -rf . # '",
            "echo \"$'\"; \\rm -rf . # '", "$'\\UFFFFFFFFrm'",
            "r{m,} -rf .", "{r,}m -rf .", "r{m, -rf .}", "{r{m,},x} -rf .",
            '"$(r\'m\' -rf .)"', '"$(r\\m -rf .)"',
            '"$(r$\'\\x6d\' -rf .)"', '"$(r{m,} -rf .)"', '"$( {r,}m -rf .)"',
            "${x:-rm} -rf .", "${x:=rm} -rf .", "${x:+rm} -rf .",
            '"${x:-rm}" -rf .', "${x:-${y:-rm}} -rf .", "${x:-r{m,}} -rf .",
            "${x:-r''m} -rf .",
            "r$(true)m -rf .", "r`true`m -rf .", 'r"$(true)"m -rf .',
            '"r$(true)m" -rf .', "/bin/r[m] -rf .", "/bin/r? -rf .", "/usr/bin/r[l-n] -rf .",
            "{r..r}m -rf .", "{q..s}m -rf .", "/bin/{r..r}m -rf .",
            "{r..s}m -rf .", "r{m..m} -rf .", "{r..r}{m..m} -rf .",
            "{a,b}"*9 + " {rm,x} -rf ."):
    assert denied(dict(bypass, tool_input={"command":cmd})), cmd
# bash joins a ${...} word to the text around it; the replacement of ${x/p/r} is a word too;
# a brace expansion too large to check must not fuse its alternatives into a harmless word
for cmd in ("${x:-r}m -rf .", "r${x-m} -rf .", '"${x:-r}"m -rf .', "${x:-${y:-r}}m -rf .",
            "${PWD/*/rm} -rf .", "${PWD//*/rm} -rf .", '"${PWD/*/r}m" -rf .',
            "echo " + "{a,b}" * 9 + "; {r,x}{m,y} -rf ."):
    assert denied(dict(bypass, tool_input={"command":cmd})), cmd
for cmd in ("echo ${x:-a}m", "echo ${PWD/#/x}", "echo {a,b}{c,d}{e,f}"):
    assert not denied(dict(bypass, tool_input={"command":cmd})), cmd
# a script handed to a shell wrapper or eval re-parses there: braces and quotes reopen
for cmd in ("bash -c 'r{m,} -rf .'", "bash -c \"{r,}m -rf .\"", "eval '{r,}m -rf .'",
            "env bash -c 'r{m,} -rf .'", "bash -c 'r\\''m -rf .'"):
    assert denied(dict(bypass, tool_input={"command":cmd})), cmd
for cmd in ("bash -c 'echo make test'", "bash -c 'echo {a,b}'"):
    assert not denied(dict(bypass, tool_input={"command":cmd})), cmd
assert not denied(dict(bypass, tool_input={"command":"echo make test"}))
assert not denied(dict(bypass, tool_input={"command":"echo '$'; echo make test # '"}))
assert not denied(dict(bypass, tool_input={"command":"{r,m} -rf ."}))
assert not denied(dict(bypass, tool_input={"command":"echo 'r{m,}'"}))
assert not denied(dict(bypass, tool_input={"command":'echo "${x:-hello}"'}))
assert not denied(dict(bypass, tool_input={"command":"echo $(date)"}))
assert not denied(dict(bypass, tool_input={"command":"echo `date`"}))
assert not denied(dict(bypass, tool_input={"command":"echo 'r..s'; echo make test # '"}))
assert tg.brace_seq("01..03") == ["01", "02", "03"]
assert tg.brace_seq("3..1") == ["3", "2", "1"]
assert tg.brace_seq("1..9..2") == ["1", "3", "5", "7", "9"]
assert denied(dict(bypass, tool_input={"command":"echo {1..300}"}))
# a command name that is a $(...), `...` or $x is unknown until run (it can be rm): never auto-approve it
for cmd in ("$(echo r)m -rf .", "`echo r`m -rf .", "$(printf rm) -rf .", "$R -rf .", "${R} -rf .",
            '"$(echo r)m" -rf .', "true && $(echo r)m -rf .", "X=1 $(echo r)m -rf .",
            "2>/dev/null $(echo r)m -rf .", "sudo $(echo r)m -rf .", "env X=1 $(echo r)m -rf .",
            "bash -c '$(echo r)m -rf .'", "echo $($(echo r)m -rf .)", "if true; then $(echo r)m -rf .; fi"):
    assert denied(dict(bypass, tool_input={"command":cmd})), cmd
for cmd in ("ls \"$HOME\"", "FOO=$(date) make test", "echo a#$(date)", "cat <$HOME/x"):
    assert not denied(dict(bypass, tool_input={"command":cmd})), cmd
assert not denied(dict(event, tool_input={"command":"rm file"}))
for raw in ("{", "{}", json.dumps(dict(bypass, tool_input={"command":"rm file"})),
            json.dumps(dict(bypass, tool_input={"command":"r''m -rf ."}))):
    out = subprocess.run([sys.executable, "-IB", path], input=raw, text=True,
                         check=True, capture_output=True, timeout=3)
    assert not out.stderr and json.loads(out.stdout) == {"hookSpecificOutput":{
        "hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}

user = Obj(id=42, is_bot=False)
msg = Obj(message_id=7, chat=Obj(type="private", id=42))
class Bot:
    async def send_message(self, **kw):
        assert kw["chat_id"] == 42 and kw["protect_content"]
        assert all(x in kw["text"] for x in ("demo", "make test", "Bash"))
        self.markup = kw["reply_markup"]
        sent.set()
        return msg

def button(text, **kw):
    return Obj(text=text, **kw)

telegram = Obj(InlineKeyboardButton=button, InlineKeyboardMarkup=lambda x:x[0],
               WebAppInfo=lambda url:url, KeyboardButton=button, ReplyKeyboardMarkup=lambda x,**kw:x[0])
sent = asyncio.Event()
relay = tg.Relay(Bot(), 42, None)

async def start():
    relay.next_send = 0
    sent.clear()
    response = asyncio.create_task(tg.ask(event))
    await asyncio.wait_for(sent.wait(), 1)
    return response

async def main():
    async with await asyncio.start_unix_server(relay.request, tg.ADDRESS):
        assert not await tg.ask(dict(event, tool_input={"command":"x"*4000}))
        result = await start()
        deny, allow = [b.callback_data for b in relay.bot.markup]
        assert len(allow) <= 64 and not await tg.ask(event)
        assert not relay.decide(Obj(id=41,is_bot=False), msg, allow, False)
        assert not relay.decide(Obj(id=42,is_bot=True), msg, allow, False)
        assert not relay.decide(user, Obj(message_id=9,chat=msg.chat), allow, False)
        for chat in [Obj(type="group",id=42), Obj(type="private",id=40)]:
            assert not relay.decide(user, Obj(message_id=7,chat=chat), allow, False)
        assert not relay.decide(user, msg, allow, True)
        assert not relay.decide(user, msg, "allow", False)
        assert relay.decide(user, msg, deny, False)
        assert not relay.decide(user, msg, allow, False)
        assert not await result
        result = await start()
        assert not relay.decide(user, msg, allow, False)
        assert relay.decide(user, msg, relay.bot.markup[1].callback_data, False)
        assert await result
        relay.url = "https://example.org/app"
        result = await start()
        data = base64.urlsafe_b64decode(relay.bot.markup[0].web_app.split("#request=")[1])
        assert b"make test" in data
        key = "crss:" + hashlib.sha256(data).hexdigest()[:32]
        assert not relay.decide(user, msg, key+":allow", False)
        assert relay.decide(user, msg, key+":allow", True)
        assert await result
        tg.TIMEOUT = .08
        result = await start()
        key = relay.key
        assert not await result
        assert not relay.decide(user, msg, key+":allow", True)
        relay.next_send = 0
        with patch.object(relay.bot, "send_message", side_effect=OSError):
            assert not await tg.ask(event)
    assert not await tg.ask(event)

with patch.dict(sys.modules, telegram=telegram):
    asyncio.run(main())
print("test-tg-approve: PASS")
PY
