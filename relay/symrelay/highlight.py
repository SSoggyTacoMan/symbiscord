"""Decide whether a message deserves the mention colour + notification tone.

The relay runs as a *bot*, but the human reading the phone is you. So "mentions
me" has to be broader than "pings the bot": friends will @ your real account,
say your name, reply to something you sent from the phone, and so on.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass
class HighlightInput:
    text: str                       # resolved plain text (mentions already turned into @names)
    author_id: int
    mentioned_user_ids: set[int]    # explicit <@id> pings
    mentioned_role_ids: set[int]
    mentions_everyone: bool         # @everyone / @here
    reply_to_mine: bool             # it replies to a message sent from the phone
    is_mine: bool                   # sent from the phone itself


@dataclass
class HighlightRules:
    bot_id: int
    user_ids: set[int]              # HIGHLIGHT_USER_IDS: your real account(s)
    words: list[str]                # HIGHLIGHT_WORDS: lowercased keywords
    bot_role_ids: set[int]          # roles the bot holds in this guild


def is_highlight(m: HighlightInput, rules: HighlightRules) -> bool:
    if m.is_mine:
        return False
    if rules.bot_id in m.mentioned_user_ids:
        return True
    if m.mentioned_user_ids & rules.user_ids:
        return True
    # TODO(you): the remaining policy is a matter of taste. Decide and implement:
    #  - Should @everyone / @here ping you? (Busy servers abuse it; a tone every
    #    announcement gets old fast on a phone you carry around.)
    #  - Should a reply to one of *your* phone-sent messages count as a mention?
    #    (Discord's own default says yes.)
    #  - Role pings: count m.mentioned_role_ids & rules.bot_role_ids?
    #  - Keywords in rules.words: plain substring ("al" matches "alarm") or
    #    whole-word match? Hint: re.search(r"\b" + re.escape(w) + r"\b", text, re.I)
    return False
