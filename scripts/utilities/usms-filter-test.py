#!/usr/bin/env python3
"""Local stand-in for `aws logs test-metric-filter`, which this Floci build does not support.

Applies the documented CloudWatch Logs text filter-pattern rules to sample messages:
  - plain terms are case-sensitive and must ALL appear          ERROR timeout
  - a quoted term matches that exact phrase, punctuation included  "ERROR USMS_EVENT"
  - ?term terms are alternatives: at least one must appear       ?ERROR ?WARN
  - -term excludes a message containing the term                 ERROR -Test
Terms are matched as substrings of the message. JSON patterns ({ $.x = ... }) are not
handled: they only apply to whole-JSON messages, which USMS_EVENT lines are not.

Usage: usms-filter-test.py '<pattern>' '<message 1>' ['<message 2>' ...]
Prints the 1-based number of each matching message, like test-metric-filter's eventNumber.
"""
import shlex
import sys


def parse(pattern):
    required, optional, excluded = [], [], []
    for term in shlex.split(pattern):
        if term.startswith("?") and len(term) > 1:
            optional.append(term[1:])
        elif term.startswith("-") and len(term) > 1:
            excluded.append(term[1:])
        else:
            required.append(term)
    return required, optional, excluded


def matches(pattern, message):
    required, optional, excluded = parse(pattern)
    if any(t in message for t in excluded):
        return False
    if not all(t in message for t in required):
        return False
    if optional and not any(t in message for t in optional):
        return False
    return True


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    pattern, messages = sys.argv[1], sys.argv[2:]
    hits = [(i, m) for i, m in enumerate(messages, 1) if matches(pattern, m)]
    print(f"pattern {pattern!r}: {len(hits)} of {len(messages)} messages match (local substitute, not test-metric-filter)")
    for i, m in hits:
        print(f"  {i}  {m[:110]}")


if __name__ == "__main__":
    main()
