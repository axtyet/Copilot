# Magpie and Linker

[Magpie](https://github.com/yetone/magpie) is a gateway for AI accounts on
your computer. It connects to every AI provider itself, so its connections
do not follow the route you choose for the programs that use it. Give it a
proxy port of its own and choose the line there.

## On the Apps page

When Magpie runs, the **Apps** page shows **Give Magpie a port of its own**:

1. Choose what it goes through: the route of **AI tools** on the Sites page
   (the default when it has one), the Home choice, a policy group or a line.
2. **Create port** adds a listener named `magpie` on a free port of this
   computer, such as `127.0.0.1:7930`.
3. **Copy address** and paste it, e.g. `http://127.0.0.1:7930`, into the proxy
   setting of a provider or key in Magpie.

The same card changes the line later, and **Remove port** takes the listener
away; clear the address in Magpie first, or its requests fail. The port works
while Linker is on, and its line applies in rule mode. If you change the AI
tools route to another group or line later, change it on the card too.

Which lines work with ChatGPT, Claude and Gemini: see
[service checks](service-checks.md).

## From a terminal

```bash
linker listener add --name magpie --listen 127.0.0.1:7930 --policy "AI"
linker listener remove --name magpie
```

`linker app list` shows `magpie` with a free address while Magpie runs.

## What Linker looks at

Whether something listens on `127.0.0.1:3425`, Magpie's usual port, and which
program that is; on macOS and Linux also whether a program named `magpie`
used the network through Linker. (Windows has another well-known program of
that name, so there only the port counts.) Linker sends Magpie no request,
does not read or write its settings, and touches no keys.
