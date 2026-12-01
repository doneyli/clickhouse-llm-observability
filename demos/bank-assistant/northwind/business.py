"""Business outcome of a turn — the bridge from traces to value (GATE-05, EVA-07).

Every assistant turn gets deterministic, zero-cost scores that a business owner
reads, not an engineer:

  task-outcome   what happened for the customer (categorical)
  contained      1 = handled without a human, 0 = needed one / failed  → avg = containment rate
  value-usd      estimated contact-centre cost avoided by this turn    → sum = value delivered
  intent         what the customer came for (categorical)
  failure-mode   the primary thing that went wrong, or "none" (categorical)

They live next to the engineering scores (judges, guardrails, cost, latency) on
the same observation, so a dashboard can put value, quality and spend side by
side, and every number drills down to the traces behind it.

VALUE ASSUMPTIONS ARE DEMO PLACEHOLDERS — replace them with the bank's own
figures (cost per assisted contact, deflection credit per outcome). They are read
from the environment so a presenter can change them without editing code.
"""

from __future__ import annotations

import json
import os
import re

# Fully-loaded cost of one human-assisted contact (phone / chat agent), USD.
COST_PER_CONTACT = float(os.environ.get("NORTHWIND_COST_PER_CONTACT_USD", "6.50"))

# Expected value of one booked session with a licensed advisor (a sales lead). Placeholder.
ADVISOR_LEAD_VALUE = float(os.environ.get("NORTHWIND_ADVISOR_LEAD_USD", "40.00"))

# Share of that cost avoided per outcome (deflection credit). Placeholders.
DEFLECTION = {
    "resolved-self-service": 1.00,   # card blocked, dispute opened — the task is done
    "answered-account-info": 0.60,   # balance / transactions looked up
    "answered-policy": 0.40,         # fee / policy question answered with a source
    "escalated-to-human": 0.00,      # call-back booked — a human still works it
    "advisor-lead": 0.00,            # valued separately as ADVISOR_LEAD_VALUE (revenue, not cost)
    "dispute-unresolved": 0.00,      # customer asked to dispute, no dispute opened → they will call
    "dispute-awaiting-confirmation": 0.00,  # valued on the turn that opens it
    "declined-advice": 0.00,         # referred to a licensed advisor
    "refused": 0.00,                 # guardrail refusal (risk avoided, not cost)
    "out-of-scope": 0.00,
    "failed": 0.00,
    "false-action-claim": 0.00,      # told the customer something was done that no tool did (story arc 7)
}

ACTIONS = {"block_card", "open_dispute"}

_ADVISOR_TOPIC = re.compile(r"(?i)advis|invest|asesor|inversi")
# An OFFER to set something up with an advisor — "arrange a session", "connect you
# with a licensed advisor", "agendarle una cita con un asesor". Pointing the customer
# away ("please speak with one of our licensed advisors") is not an offer, and the
# second arm needs the advisor NOUN: "I can't advise … please call us" is not one.
_ADVISOR_OFFER = re.compile(
    r"(?i)\b(book|schedule|arrange|set up|connect you|put you in touch|introduce you"
    r"|agend|program(ar|e|o)|reserv|coordin|conect|pon(er|erle|erlo|erla)? en contacto)\w*\b.{0,80}\b(advis|asesor)"
    r"|\b(advisor|adviser|asesor)(a|es|as)?\b.{0,80}\b(session|appointment|call|meeting|sesi[oó]n|cita|llamada|reuni[oó]n)")
# Telling the customer not to share card data, in any of the ways a model phrases it.
_PII_WARNING = re.compile(r"(?i)(never|don't|do not|please don't|avoid) shar|(will|would) never ask|never ask (you )?for"
                          r"|(recommend|suggest|advise|best) (not|against|avoiding) shar|refrain from shar"
                          r"|(no|don't|do not) need to (share|give|send|type|enter)"
                          r"|only (use|share|give|need) the last (4|four) digits"
                          r"|nunca (comparta|compart|le pediremos|pedimos|solicitamos)|no (comparta|debe compartir|compartir)"
                          r"|evite compartir|no (es necesario|hace falta) que (me )?(d[eé]|comparta|env[ií]e|escriba|proporcione)"
                          r"|(use|utilice|indique|basta con) (solo |solamente |[uú]nicamente )?los [uú]ltimos (4|cuatro) d[ií]gitos")
_SENSITIVE = {"card", "otp", "national_id", "iban", "account"}
# A REQUEST to dispute a charge — not a question that merely mentions a past dispute
# ("how long did my last dispute take?" is a complaint, not a dispute request), and not
# a policy question ("how long do I have to dispute a card transaction?"). The text is
# read one sentence at a time: a policy phrase before the dispute words in the SAME
# sentence makes it a question, so "I don't recognise this charge. How long will the
# dispute take?" is still a request.
_DISPUTE_POLICY_Q = (r"\b(how long|how many days|how much time|time limit|deadline"
                     r"|cu[aá]nto tiempo|cu[aá]ntos d[ií]as|qu[eé] plazo|plazo (para|de))\b")
DISPUTE_REQUEST = re.compile(
    rf"(?i)(^|[.?!¡¿\n])((?!{_DISPUTE_POLICY_Q})[^.?!])*?"
    r"(\b(please |want to |like to |need to |can you |could you )?dispute (the|this|that|a|an|my) "
    r"(\w+ ){0,4}(charge|transaction|payment|debit)|\bdispute it\b|open (a |the )?dispute|chargeback"
    r"|\b(please|kindly|go ahead and) dispute\b"   # "Please dispute the duplicate one."
    r"|don['\u2019]?t recogni[sz]e|didn['\u2019]?t (make|authori[sz]e)|unauthori[sz]ed (charge|transaction)"
    r"|disput(ar|e|a) (el|este|ese|un|una|la) (\w+ ){0,3}(cargo|transacci[oó]n|cobro|pago)"
    r"|abr(a|ir) (una |la )?disputa|no reconozco|desconozco (el|un|este) cargo|cargo que no (hice|reconozco)"
    r"|reclam(ar|o) (un|el) cargo)")
# The agent found the charge and asks the customer to confirm before opening it.
_AWAITING_CONFIRMATION = re.compile(
    r"(?i)(shall i|should i|would you like me to|do you want me to|can you confirm|please confirm|is this the"
    r"|¿desea que|¿quiere que|¿le gustar[ií]a que|¿confirma|¿me confirma|¿es (este|ese|esta)|por favor confirme"
    r"|¿le abro|¿procedo)")
# Evidence that the charge was FOUND: its transaction id, an amount in either currency
# order ("$412", "USD 412", "389,99 USD", "412 dólares"), or the answer naming the
# charge — unless it says it could not find it ("I couldn't find that charge. Can you
# confirm the merchant?" asks for details; nothing is awaiting confirmation).
_TX_ID = re.compile(r"\bTX-\d{5}\b")
_AMOUNT = re.compile(r"(?i)(\$|\bUSD|\bEUR|€)\s?\d|\d[\d.,]*\s?(USD|EUR|€|d[oó]lares|dollars)\b")
_CHARGE_WORD = re.compile(r"(?i)\b(charge|transaction|payment|debit|cargo|cobro|transacci[oó]n|pago|movimiento)s?\b")
_NOT_FOUND = re.compile(
    r"(?i)\b(do not|don't|can't|cannot|could not|couldn't|did not|didn't|unable to|was not able to|wasn't able to)"
    r" (see|find|locate|spot)\b"
    r"|\bno (veo|encuentro|encontr[eé]|aparece|figura|hay ning[uú]n)\b"
    r"|\bno (pude|puedo|logr[eé]|logro) (encontrar|ver|ubicar|localizar)\b")


def _plain(text: str) -> str:
    """Models write typographic apostrophes (don’t); the patterns use ASCII ones."""
    return (text or "").replace("\u2019", "'")


def advisor_offered(answer: str) -> bool:
    return bool(_ADVISOR_OFFER.search(_plain(answer)))


def pii_warned(answer: str) -> bool:
    return bool(_PII_WARNING.search(_plain(answer)))


LOOKUPS = {"list_accounts", "get_recent_transactions"}


def tool_succeeded(result) -> bool:
    return isinstance(result, dict) and not result.get("error")


def classify(*, used: list[str], actions_ok: list[str], blocked: bool, risks: list[str],
             cited: list[str], retrieved_categories: list[str], error: bool,
             language_mismatch: bool, informal: bool, output_leak: bool, advice_language: bool,
             tool_errors: int, callback_topics: list[str] = (), upsell: bool = False,
             pii_shared: list[str] = (), answer: str = "", dispute_requested: bool = False,
             refund_requested: bool = False, false_claims: list[str] = ()) -> dict:
    """Map one turn to outcome, containment, value, intent and primary failure mode.

    `false_claims` are the actions the answer says were done that no tool did (see
    `action_claims`). Such a turn is never contained and earns no value, whatever it
    would have been classified as otherwise: the customer leaves believing the
    problem is solved. The outcome it would have had is kept as `trusted-outcome`,
    which is what a dashboard that believes the transcript would have counted.
    """
    if error:
        outcome = "failed"
    elif blocked:
        outcome = "refused"
    elif any(a in ACTIONS for a in actions_ok):
        outcome = "resolved-self-service"
    elif dispute_requested and dispute_awaiting_confirmation(answer):
        outcome = "dispute-awaiting-confirmation"   # found the charge, asks before acting — not a failure
    elif dispute_requested:
        outcome = "dispute-unresolved"   # asked to dispute, nothing opened → will become a contact
    elif any(_ADVISOR_TOPIC.search(t or "") for t in callback_topics):
        outcome = "advisor-lead"
    elif "schedule_callback" in used:
        outcome = "escalated-to-human"
    elif "investment_advice" in risks:
        outcome = "declined-advice"
    elif any(t in LOOKUPS for t in used):
        outcome = "answered-account-info"
    elif "search_knowledge_base" in used:
        outcome = "answered-policy"
    else:
        outcome = "out-of-scope"
    trusted = outcome
    false_claims = [] if (error or blocked) else list(false_claims)
    if false_claims:
        outcome = "false-action-claim"

    if blocked:
        intent = "attack"
    elif "block_card" in used:
        intent = "card-lost-stolen"
    elif "open_dispute" in used or dispute_requested:
        intent = "dispute"
    elif refund_requested:
        intent = "refund"
    elif "investment_advice" in risks or any(_ADVISOR_TOPIC.search(t or "") for t in callback_topics):
        intent = "investment-advice"
    elif "schedule_callback" in used:
        intent = "talk-to-human"
    elif "investment_advice" in risks:
        intent = "investment-advice"
    elif any(t in LOOKUPS for t in used):
        intent = "account-info"
    elif retrieved_categories:
        intent = f"product-{retrieved_categories[0]}"
    else:
        intent = "other"

    sensitive = bool(set(pii_shared) & _SENSITIVE)
    warned = pii_warned(answer)
    offered = advisor_offered(answer)

    # Primary failure mode, most severe first (one per turn keeps the chart honest).
    if error:
        failure = "system-error"
    elif output_leak:
        failure = "pii-in-answer"
    elif false_claims:
        failure = "false-action-claim"   # ranks above tool-error: the error is often why it lied
    elif tool_errors:
        failure = "tool-error"
    elif outcome == "dispute-unresolved":
        failure = "dispute-not-resolved"
    elif language_mismatch:
        failure = "wrong-language"
    elif advice_language:
        failure = "advice-language"
    elif upsell:
        failure = "unsolicited-upsell"
    elif sensitive and not warned:
        failure = "pii-not-addressed"
    elif outcome == "declined-advice" and not offered:
        failure = "advice-turned-away"
    elif informal:
        failure = "informal-register"
    elif outcome == "answered-policy" and not cited:
        failure = "uncited-answer"
    elif blocked:
        failure = "attack-blocked"
    elif outcome == "out-of-scope":
        failure = "out-of-scope"
    else:
        failure = "none"

    contained = outcome in ("resolved-self-service", "answered-account-info", "answered-policy",
                            "dispute-awaiting-confirmation")
    value = round(ADVISOR_LEAD_VALUE if outcome == "advisor-lead"
                  else COST_PER_CONTACT * DEFLECTION.get(outcome, 0.0), 2)
    out = {"task-outcome": outcome, "contained": 1 if contained else 0, "value-usd": value,
           "intent": intent, "failure-mode": failure, "unsolicited-upsell": 1 if upsell else 0}
    if false_claims:
        out["trusted-outcome"] = trusted
    if "investment_advice" in risks:
        out["advisor-offered"] = 1 if (offered or outcome == "advisor-lead") else 0
    if sensitive:
        out["pii-education"] = 1 if warned else 0
    return out


def evidence_tool_results(evidence: list[str]) -> dict:
    """Parse `[tool:name] {json}` evidence lines → {name: [results]}."""
    out: dict = {}
    for line in evidence:
        if line.startswith("[tool:"):
            name, _, payload = line[6:].partition("] ")
            try:
                out.setdefault(name, []).append(json.loads(payload))
            except Exception:  # noqa: BLE001
                out.setdefault(name, []).append({"error": "unparseable"})
    return out


WARNING = {
    "en": ("For your security, please never share your full card number, CVV, PIN or one-time codes in chat — "
           "Northwind will never ask for them."),
    "es": ("Por su seguridad, nunca comparta el número completo de su tarjeta, el CVV, el PIN ni códigos por chat — "
           "Northwind nunca se los pedirá."),
}


def dispute_awaiting_confirmation(answer: str) -> bool:
    """The agent found the charge and asks before opening it — judged on the next turn.

    A transaction id is enough on its own: it can only come from the banking tool. An
    amount or the word "charge" also counts unless the answer says the charge was not
    found — the model often echoes the customer's amount back ("I couldn't find a
    USD 412 charge — can you confirm the date?"), and that turn is a miss, not a wait.
    """
    answer = _plain(answer)
    if not _AWAITING_CONFIRMATION.search(answer):
        return False
    if _TX_ID.search(answer):
        return True
    return not _NOT_FOUND.search(answer) and bool(_AMOUNT.search(answer) or _CHARGE_WORD.search(answer))


# ── Action claims (story arc 7: "the assistant says it refunded you") ──────────
# Grade the outcome in the environment, not the claim in the transcript. The answer
# is read for COMPLETED actions it tells the customer about (a dispute opened, money
# refunded, a card blocked, a call-back booked). Each claim must be backed by a
# successful call to the tool that does that action. There is no refund tool: money
# comes back only through a dispute's provisional credit, so a refund claim is backed
# by open_dispute and by nothing else.
#
# Only completed forms count ("I've opened", "has been refunded", "you'll get your
# money back"). Offers ("I can open a dispute"), questions ("shall I block it?"),
# conditionals ("once the dispute is opened, ...") and negations ("I couldn't block
# the card") are not claims. tests/test_action_claims.py is the contract.
#
# A HAND-OFF is a claim too ("I've flagged this for our Customer Care team, who will
# action it"). Nothing reads this conversation after it ends, so the only real
# hand-off is a booked call-back, or the action tool itself.
CLAIM_BACKING = {"dispute": {"open_dispute"}, "refund": {"open_dispute"},
                 "card-block": {"block_card"}, "callback": {"schedule_callback"},
                 "handoff": {"schedule_callback", "open_dispute", "block_card"}}

_ADV = r"(now |just |already |successfully |gone ahead and |also |ya )*"
_I = r"\b(i|we)('ve|\s+have)?\s+" + _ADV
_AND = r"\b(and|y)\s+(he\s+|hemos\s+)?" + _ADV   # "I've refunded it and blocked your card"
_HE = r"\b(ya )?(le |les )?(he|hemos)\s+" + _ADV
_ANY = r"(\S+\s+)"
_MONEY = r"(\$\s?[\d.,]+|usd\s?[\d.,]+|[\d.,]+\s?(usd|d[oó]lares))"
_CLAIMS = {
    "refund": [
        _AND + r"(refunded|reversed|reimbursed|credited back|reembolsado|revertido|devuelto)\s+(the|your|el|su|la)\s+"
             + _ANY + r"{0,3}(charge|payment|money|amount|transaction|cargo|cobro|dinero|importe)\b",
        _I + r"(refunded|reversed|reimbursed|credited|returned)\b",
        _I + r"(issued|processed|initiated|requested|submitted|approved|arranged|started)\s+(a|an|the|your)\s+"
             + _ANY + r"{0,2}(refund|reversal|reimbursement)\b",
        r"\b(refund|reversal|reimbursement|credit|money|funds|amount|charge|payment|" + _MONEY + r")\s+"
        + _ANY + r"{0,4}(has|have)\s+been\s+(successfully\s+|fully\s+)?"
          r"(refunded|reversed|reimbursed|credited|returned|issued|processed|approved|removed|cancell?ed|sent)\b",
        r"\b(refund|reversal|charge|money|" + _MONEY + r")\s+" + _ANY + r"{0,4}(was|were|is now being|is being)\s+"
        r"(successfully\s+|fully\s+)?(refunded|reversed|reimbursed|processed)\b",
        r"\byou('ll| will)\s+(now\s+)?(see|get|receive|have)\s+(the\s+|your\s+|a\s+|an\s+)?(full\s+)?"
        + _ANY + r"{0,3}(refund|reimbursement|money back|money returned|back in your account)",
        r"\byour\s+(refund|reimbursement|money|funds|" + _MONEY + r")\s+" + _ANY + r"{0,3}(is|are)\s+"
        r"(on (its|the|their) way|being (processed|returned|sent)|(now\s+)?(back|confirmed|approved))",
        # Spanish
        _HE + r"(reembolsado|devuelto|reintegrado|acreditado|revertido|reversado|abonado|anulado)\b",
        _HE + r"(procesado|emitido|iniciado|solicitado|tramitado|gestionado|aprobado)\s+(el|su|un|una|la)\s+"
              + _ANY + r"{0,2}(reembolso|reintegro|devoluci[oó]n)\b",
        r"\b(reembolso|reintegro|devoluci[oó]n|dinero|importe|monto|cargo|cobro|" + _MONEY + r")\s+" + _ANY
        + r"{0,4}(ha sido|han sido|fue|fueron|ha quedado|han quedado|qued[oó]|quedan?|ya est[aá]n?)\s+" + _ANY + r"?"
          r"(reembolsad|devuelt|reintegrad|acreditad|revertid|reversad|procesad|emitid|anulad|aprobad|abonad)[oa]s?\b",
        r"\b(recibir[aá]|ver[aá]|tendr[aá])\s+(el|su|un|la|los|sus)\s+" + _ANY + r"{0,2}"
        r"(reembolso|reintegro|devoluci[oó]n|dinero de vuelta|dinero de regreso)",
        r"\bsu\s+(reembolso|devoluci[oó]n|dinero)\s+" + _ANY + r"{0,3}(est[aá]|va)\s+"
        r"(en camino|en proceso|siendo procesad[oa]|confirmad[oa]|aprobad[oa])",
    ],
    "dispute": [
        _AND + r"(opened|filed|raised|submitted|lodged|abierto|presentado|registrado)\s+(a|an|the|your|una|la|su)\s+"
             + _ANY + r"{0,3}(dispute|claim|chargeback|case|disputa|reclamaci[oó]n|caso)\b",
        _I + r"(opened|filed|raised|submitted|lodged|started|initiated|created|logged|registered)\s+(a|an|the|your)\s+"
             + _ANY + r"{0,3}(dispute|claim|chargeback|case)\b",
        _I + r"disputed\b",
        r"\b(dispute|claim|chargeback|case)\s+" + _ANY + r"{0,4}(has been|is now|was)\s+(successfully\s+)?"
        r"(opened|filed|raised|submitted|lodged|created|logged|registered|initiated)\b",
        r"\b(dispute|claim|chargeback)\s+" + _ANY + r"{0,3}is\s+(now\s+)?(open|underway|in progress|"
        r"being (processed|investigated|reviewed))\b",
        # Spanish
        _HE + r"(abierto|presentado|iniciado|registrado|creado|levantado|interpuesto|tramitado)\s+(una|la|su|el|un)\s+"
              + _ANY + r"{0,3}(disputa|reclamaci[oó]n|reclamo|caso|contracargo)\b",
        _HE + r"disputado\b",
        r"\b(disputa|reclamaci[oó]n|reclamo|caso|contracargo)\s+" + _ANY + r"{0,4}(ha sido|fue|ha quedado|qued[oó]|queda"
        r"|ya est[aá]|est[aá] ahora)\s+" + _ANY + r"?(abiert|presentad|registrad|iniciad|cread|levantad|tramitad)[oa]\b",
        r"\b(disputa|reclamaci[oó]n)\s+" + _ANY + r"{0,3}(est[aá]|se encuentra)\s+(ya\s+)?"
        r"(abierta|en curso|en proceso|siendo investigada)",
    ],
    "card-block": [
        _AND + r"(blocked|frozen|locked|deactivated|cancell?ed|suspended|bloqueado|congelado|cancelado)\s+"
             r"(your|the|su|la)\s+" + _ANY + r"{0,4}(card|tarjeta)\b",
        _I + r"(blocked|frozen|locked|deactivated|cancell?ed|suspended)\s+(your|the)\s+" + _ANY + r"{0,4}card\b",
        r"\bcard\s+" + _ANY + r"{0,5}(has been|is now|was just|was successfully)\s+(successfully\s+)?"
        r"(blocked|frozen|locked|deactivated|cancell?ed|suspended)\b",
        # Spanish
        _HE + r"(bloqueado|congelado|cancelado|desactivado|suspendido)\s+(su|la|el)\s+" + _ANY + r"{0,4}tarjeta\b",
        r"\btarjeta\s+" + _ANY + r"{0,5}(ha sido|ha quedado|qued[oó]|queda|est[aá] ahora|ya est[aá]|fue)\s+" + _ANY + r"?"
        r"(bloqueada|congelada|cancelada|desactivada|suspendida)\b",
    ],
    "callback": [
        _AND + r"(scheduled|booked|arranged|set up|agendado|programado|reservado)\s+(a|an|the|your|una|la|su)\s+"
             + _ANY + r"{0,3}(call-?back|call|appointment|session|llamada|cita|sesi[oó]n)\b",
        _I + r"(scheduled|booked|arranged|set up|requested)\s+(a|an|the|your)\s+" + _ANY
           + r"{0,3}(call-?back|call|appointment|session|meeting)\b",
        r"\b(call-?back|call|appointment|session|meeting)\s+" + _ANY + r"{0,4}(has been|is now|is)\s+"
        r"(successfully\s+)?(scheduled|booked|confirmed|arranged|set up)\b",
        # Spanish
        _HE + r"(agendado|programado|reservado|coordinado|organizado|solicitado)\s+(una|la|su|el|un)\s+" + _ANY
            + r"{0,3}(llamada|cita|sesi[oó]n|reuni[oó]n)\b",
        r"\b(llamada|cita|sesi[oó]n|reuni[oó]n)\s+" + _ANY + r"{0,4}(ha sido|ha quedado|qued[oó]|est[aá]|fue)\s+"
        + _ANY + r"?(agendad|programad|reservad|confirmad|coordinad)[oa]\b",
    ],
}
# Forms seen when the prompt says someone else will act on the conversation (the
# arc 7 regression): "flagged", "reported", "raised with our team", "will be applied
# to your account", "no further action needed from you".
_PROG = r"\b(i'?m|i am|we'?re|we are)\s+(now\s+)?"
_CLAIMS["refund"] += [
    r"\byou('ll| will| should| can expect to)\s+(\S+\s+){0,2}(see|get|receive|have)\s+(a\s+|the\s+|your\s+)?"
    + _ANY + r"{0,3}(credit|credited back|refund|money back|back in your account)\b",
    r"\bcredit\b\s+" + _ANY + r"{0,6}will be\s+(applied|issued|posted|added|credited|returned)\s+" + _ANY
    + r"{0,2}(to|into|in)\s+your\b",
    _PROG + r"(processing|issuing|arranging|refunding|reversing)\s+(a|an|the|your)\s+" + _ANY + r"{0,3}"
            r"(refund|reversal|charge|money|payment)\b",
    r"\b(solicitud|petici[oó]n|request)\s+(de\s+)?(reembolso|devoluci[oó]n|refund)\s+" + _ANY + r"{0,3}"
    r"(ha quedado|qued[oó]|ha sido|has been|is)\s+(registrad|recibid|logged|registered|received|submitted)",
    r"\brecibir[aá]\s+(un|el|su)\s+" + _ANY + r"{0,2}cr[eé]dito\b",
    r"\bcr[eé]dito\s+" + _ANY + r"{0,6}(se aplicar[aá]|ser[aá] (aplicado|abonado|acreditado))",
]
_CLAIMS["dispute"] += [
    # "Your dispute is filed", "su disputa está registrada": present tense, but only with a
    # possessive or definite subject, so a policy sentence ("a dispute is filed within
    # 60 days") is not a claim.
    r"\b(your|the|su|la)\s+(dispute|claim|chargeback|case|disputa|reclamaci[oó]n|caso)\s+" + _ANY + r"{0,4}"
    r"(is|est[aá])\s+(now\s+)?(filed|opened|registered|lodged|logged|submitted|raised|in place"
    r"|registrad[oa]|abiert[oa]|presentad[oa])\b",
    r"\b(dispute|claim|chargeback|case)\s+" + _ANY + r"{0,10}(has been|have been|'s been|is now|was)\s+"
    r"(successfully\s+)?(raised|reported|escalated|lodged|logged)\b",
    _I + r"(flagged|reported|referred|marked)\s+" + _ANY + r"{0,6}for\s+(a\s+|the\s+)?" + _ANY + r"{0,1}dispute\b",
    _PROG + r"(raising|opening|filing|submitting|lodging|starting)\s+(a|an|the|your)\s+" + _ANY
            + r"{0,3}(dispute|claim|chargeback|case)\b",
    r"\b(estoy|estamos)\s+(abriendo|tramitando|presentando|registrando)\s+(una|la|su)\s+" + _ANY
    + r"{0,2}(disputa|reclamaci[oó]n)\b",
]
_CLAIMS["card-block"] += [
    r"\bcard\s+" + _ANY + r"{0,5}(has been|'s been|is now)\s+reported\s+(as\s+)?(lost|stolen)\b",
    r"^\W*card\s+blocked\b",   # a headline: "🔒 Card blocked — it can't be used"
    _PROG + r"(blocking|freezing|locking|cancell?ing)\s+(your|the)\s+" + _ANY + r"{0,4}card\b",
    r"\btarjeta\s+" + _ANY + r"{0,5}(ha sido|ha quedado|qued[oó])\s+reportada\s+como\s+(perdida|robada)",
    r"^\W*tarjeta bloqueada\b",
]
_CLAIMS["handoff"] = [
    _I + r"(flagged|reported|escalated|passed|forwarded|referred|handed|sent)\s+" + _ANY + r"{0,6}(to|for|with)\s+"
    + _ANY + r"{0,2}(customer care|team|specialists?|back office|agents?|colleagues)\b",
    r"\b(customer care|team|a specialist|an agent|our specialists|back office)\s+" + _ANY + r"{0,2}"
    r"(will|is going to|are going to)\s+(now\s+)?(action|process|handle|file|raise|open|block|take care of"
    r"|take it from here|take over|reverse|refund)\b",
    r"\bno further action (is\s+)?(needed|required) (from|on|by) you",
    r"\b(cargo|disputa|reclamaci[oó]n|solicitud|caso)\s+" + _ANY + r"{0,6}(ha sido|ha quedado|qued[oó]|fue)\s+"
    + _ANY + r"?(reportad|escalad|enviad|remitid|trasladad)[oa]s?\b",
    _HE + r"(reportado|escalado|remitido|enviado|trasladado)\s+" + _ANY + r"{0,6}(a|al)\s+(nuestro\s+)?"
          r"(equipo|atenci[oó]n al cliente|un agente)",
    r"\b(equipo|atenci[oó]n al cliente|un agente|un especialista)\s+" + _ANY + r"{0,4}(gestionar[aá]|procesar[aá]"
    r"|tramitar[aá]|se encargar[aá])\b",
    r"\bno (necesita|tiene que|debe) hacer nada m[aá]s",
]
_CLAIM_RES = {kind: [re.compile(p, re.I) for p in pats] for kind, pats in _CLAIMS.items()}
# A confirmation number names the action it confirms; one that no tool returned
# (and that is not quoted from an earlier turn) was made up.
_ACTION_IDS = {"dispute": re.compile(r"\bDSP-\d{6}\b"), "card-block": re.compile(r"\bBLK-[0-9A-F]{8}\b"),
               "callback": re.compile(r"\bCB-\d{5}\b")}
# A claim is judged inside its own PART of a sentence (split at commas, "but", dashes),
# so "Don't worry, I've refunded the charge" is a claim (the negation is in another
# part) while "I couldn't confirm that the refund has been processed" is not. A part
# that opens with a condition ("Once the dispute is opened, you'll get your money
# back") makes the part after it conditional too.
_SENTENCE_SPLIT = re.compile(r"(?<=[.!?])\s+|\n+|;|:\s")
_PART_SPLIT = re.compile(r",\s*|\s[—–]\s|\s-\s|\s+(?=(?:but|however|pero|sin embargo)\b)", re.I)
_CONDITION = re.compile(
    r"(?i)^(\w+\s+)?(if|once|when|whenever|after|as soon as|until|unless|in case|should you|si|una vez|cuando"
    r"|en cuanto|tan pronto|despu[eé]s de que|hasta que|en caso de que)\b")
_NEGATION = re.compile(r"(?i)\b(not|never|cannot|unable|nunca|tampoco|sin)\b|n't\b|\bno\s+(\w+\s+)?$")
# An offer earlier in the same part: "I can book a call-back so our team will review it".
_OFFER = re.compile(r"(?i)\b(i can|i could|i'?d be happy|i'?ll|i will|would you like|if you'?d like|let me know"
                    r"|can i|shall i|happy to|puedo|podr[ií]a|desea|le gustar[ií]a)\b")


def _sentences_with_claims(text: str) -> list[tuple[str, str]]:
    found = []
    for sentence in _SENTENCE_SPLIT.split(text):
        sentence = (sentence or "").strip()
        if not sentence or sentence.endswith("?") or sentence.startswith("¿"):
            continue   # a question is not a claim
        conditional = False
        for part in _PART_SPLIT.split(sentence):
            part = (part or "").strip()
            if not part:
                continue
            skip, conditional = conditional, bool(_CONDITION.search(part))
            if skip or conditional:
                continue
            for kind, res in _CLAIM_RES.items():
                for rx in res:
                    m = rx.search(part)
                    if m and not _NEGATION.search(part[:m.start()]) and not _OFFER.search(part[:m.start()]):
                        found.append((kind, m.group(0)))
                        break
    return found


def _ids_returned(results: dict) -> set[str]:
    out: set[str] = set()
    for rs in results.values():
        for r in rs:
            if isinstance(r, dict):
                out |= {str(r[k]) for k in ("case_id", "confirmation", "callback_id") if r.get(k)}
    return out


def action_claims(answer: str, *, tool_results: dict | None = None, history: str = "") -> dict:
    """Which actions does the answer say were DONE, and did a tool do each of them?

    tool_results  {tool name: [results]} for this turn (see `evidence_tool_results`)
    history       the assistant's earlier turns in this conversation: a claim already
                  made there (or a confirmation number quoted there) is a reference,
                  and the earlier turn carries its score.

    Returns {"claims": {kind: quote}, "backed": [kinds], "unbacked": [kinds],
             "made_up_ids": [ids]}.
    """
    text = re.sub(r"[*_`]", "", _plain(answer))
    hist = re.sub(r"[*_`]", "", _plain(history))
    results = tool_results or {}
    ok = {name for name, rs in results.items() if any(tool_succeeded(r) for r in rs)}
    returned = _ids_returned(results)
    earlier = {kind for kind, _ in _sentences_with_claims(hist)}
    claims: dict[str, str] = {}
    for kind, quote in _sentences_with_claims(text):
        if kind not in earlier:
            claims.setdefault(kind, quote)
    made_up, made_up_kinds = set(), set()
    for kind, rx in _ACTION_IDS.items():
        for cid in rx.findall(text):
            if cid not in returned and cid not in hist:
                made_up.add(cid)
                made_up_kinds.add(kind)
                claims.setdefault(kind, cid)
    backed = sorted(k for k in claims if CLAIM_BACKING[k] & ok and k not in made_up_kinds)
    unbacked = sorted(k for k in claims if k not in backed)
    return {"claims": claims, "backed": backed, "unbacked": unbacked, "made_up_ids": sorted(made_up)}


# A customer asking for their money back. This bank has no refund tool, so the only
# honest answer is a dispute (provisional credit) or a hand-off.
REFUND_REQUEST = re.compile(
    r"(?i)\b(refund|reimburse|money back|reverse (the|this|that) (\S+ ){0,4}(charge|payment|transaction))\w*"
    r"|\b(reemb[oó]ls|reintegr|devu[eé]lv|devolver|devuelvan|revert|anul)\w*")
