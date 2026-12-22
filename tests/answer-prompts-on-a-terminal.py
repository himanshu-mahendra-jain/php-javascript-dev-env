#!/usr/bin/env python3
"""Runs a command on a new terminal and types an answer at each prompt.

Usage: answer-prompts-on-a-terminal.py '<prompt>=<answer>'... -- <command>...

local/local-setup.sh asks for the Git name and email only when its input is
a terminal, and a test has no terminal and nobody to type. This program gives
the command a pseudo-terminal, copies what the command prints to its own
output, and types an answer when the text of its prompt appears. A prompt
that never appears gets no answer.

It exits with the command's exit status.
"""

import os
import pty
import sys

# The longest prompt is far shorter than this. Only this much of the output
# is kept for the search, so that a long run does not fill the memory.
SEARCH_WINDOW = 4096


def main():
    try:
        separator = sys.argv.index("--")
    except ValueError:
        sys.exit(__doc__)
    answers = [argument.split("=", 1) for argument in sys.argv[1:separator]]
    command = sys.argv[separator + 1:]
    if not command or any(len(answer) != 2 for answer in answers):
        sys.exit(__doc__)

    pid, terminal = pty.fork()
    if pid == 0:
        os.execvp(command[0], command)

    recent = b""
    while True:
        # Reading fails with an I/O error when the command has exited and
        # closed its side of the terminal. That is the normal end.
        try:
            output = os.read(terminal, 4096)
        except OSError:
            break
        if not output:
            break
        sys.stdout.buffer.write(output)
        sys.stdout.buffer.flush()
        recent = (recent + output)[-SEARCH_WINDOW:]
        for answer in answers:
            prompt, text = answer
            if prompt.encode() in recent:
                os.write(terminal, text.encode() + b"\n")
                answers.remove(answer)
                # The output so far is dropped so that the same prompt text
                # is not found a second time.
                recent = b""
                break

    _, status = os.waitpid(pid, 0)
    sys.exit(os.waitstatus_to_exitcode(status))


if __name__ == "__main__":
    main()
