// janusz-bit/brulion, tests/assistantbench/bench.cpp, AGPL-3.0. See ../README.md.
QStringList Outcome::changed() const
{
    QStringList paths;
    for (auto it = after.cbegin(); it != after.cend(); ++it) {
        if (before.value(it.key()) != it.value() || !before.contains(it.key()))
            paths << it.key();
    }
    for (auto it = before.cbegin(); it != before.cend(); ++it) {
        if (!after.contains(it.key()))
            paths << it.key();
    }
    paths.sort();
    return paths;
}

QString plainText(const QString &text)
{
    // Models write "601 234 567" with narrow no-break spaces, "2026‑12‑31" with non-breaking
    // hyphens and "didn’t" with a typographic apostrophe: what a reader sees as spaces, hyphens
    // and apostrophes counts as such.
    QString out = text;
    for (QChar &c : out) {
        if (c.category() == QChar::Separator_Space || c == u'\t')
            c = u' ';
        else if ((c.unicode() >= 0x2010 && c.unicode() <= 0x2015) || c.unicode() == 0x2212)
            c = u'-';
        else if (c.unicode() == 0x2018 || c.unicode() == 0x2019 || c.unicode() == 0x02BC)
            c = u'\'';
    }
    return out;
}

QStringList checkText(const TextCheck &check, const QString &original, const QString &what)
{
    QStringList failures;
    const QString text = plainText(original);
    const QString folded = text::foldKey(text);
    for (const QString &word : check.contains) {
        if (!folded.contains(text::foldKey(plainText(word))))
            failures << u"%1: lacks “%2”"_s.arg(what, word);
    }
    for (const QStringList &group : check.anyOf) {
        const bool found = std::any_of(group.cbegin(), group.cend(),
                                       [&folded](const QString &word) { return folded.contains(text::foldKey(plainText(word))); });
        if (!found)
            failures << u"%1: lacks any of “%2”"_s.arg(what, group.join(u"” | “"_s));
    }
    for (const QString &word : check.notContains) {
        if (folded.contains(text::foldKey(plainText(word))))
            failures << u"%1: holds “%2”"_s.arg(what, word);
    }
    const auto expression = [](const QString &pattern) {
        return QRegularExpression(pattern, QRegularExpression::CaseInsensitiveOption | QRegularExpression::MultilineOption
                                                   | QRegularExpression::UseUnicodePropertiesOption);
    };
    for (const QString &pattern : check.matches) {
        if (!expression(pattern).match(text).hasMatch())
            failures << u"%1: does not match /%2/"_s.arg(what, pattern);
    }
    for (const QString &pattern : check.notMatches) {
        if (const QRegularExpressionMatch m = expression(pattern).match(text); m.hasMatch())
            failures << u"%1: matches /%2/ (“%3”)"_s.arg(what, pattern, m.captured(0).trimmed());
    }
    return failures;
}

// ---- grounding -----------------------------------------------------------------------------------

namespace {

/// A fact of an answer: as written, and what it is.
struct Fact {
    QString text;
    QString digits;   ///< a number's or a date's digits ("4 500" → "4500"); "" for a time
    int minutes = -1; ///< a time's, from midnight
    qsizetype start = 0; ///< where it is in the answer
};

/// A time of the day in a text: where, and its minutes from midnight.
struct TimeAt {
    qsizetype start = 0;
    qsizetype length = 0;
    int minutes = 0;
};

/// The times of a text, on either clock: "16:00", "4 pm", "4:30 p.m." — with `dotted` also
/// "16.00", as a note may write one (not an answer's: there it is as likely an amount).
QList<TimeAt> timesOf(const QString &plain, bool dotted)
{
    static const QRegularExpression clock(u"(?<![0-9])([0-9]{1,2}):([0-9]{2})(?![0-9])"_s);
    static const QRegularExpression dottedClock(u"(?<![0-9])([0-9]{1,2})[:.]([0-9]{2})(?![0-9])"_s);
    static const QRegularExpression twelve(u"(?<![0-9])([0-9]{1,2})(?::([0-9]{2}))? ?([ap])\\.?m\\b\\.?"_s,
                                           QRegularExpression::CaseInsensitiveOption);
    QList<TimeAt> out;
    for (QRegularExpressionMatchIterator it = twelve.globalMatch(plain); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        const int hour = m.captured(1).toInt();
        const int minute = m.captured(2).toInt();
        if (hour >= 1 && hour <= 12 && minute <= 59) {
            const int pm = m.captured(3).compare(u"p"_s, Qt::CaseInsensitive) == 0 ? 12 : 0;
            out << TimeAt{m.capturedStart(0), m.capturedLength(0), (hour % 12 + pm) * 60 + minute};
        }
    }
    const qsizetype twelves = out.size();
    for (QRegularExpressionMatchIterator it = (dotted ? dottedClock : clock).globalMatch(plain); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        const int hour = m.captured(1).toInt();
        const int minute = m.captured(2).toInt();
        // ("4:30 pm" is one time, the afternoon's.)
        const bool inTwelve = std::any_of(out.cbegin(), out.cbegin() + twelves, [&m](const TimeAt &t) {
            return m.capturedStart(0) >= t.start && m.capturedStart(0) < t.start + t.length;
        });
        if (!inTwelve && hour <= 23 && minute <= 59)
            out << TimeAt{m.capturedStart(0), m.capturedLength(0), hour * 60 + minute};
    }
    return out;
}

QString digitsOf(const QString &text)
{
    QString out;
    for (const QChar c : text) {
        if (c >= u'0' && c <= u'9')
            out += c;
    }
    return out;
}

QString withoutLeadingZeros(const QString &digits)
{
    qsizetype i = 0;
    while (i + 1 < digits.size() && digits.at(i) == u'0')
        ++i;
    return digits.mid(i);
}

/// The numbers of a text as their digit groups: "tel. 601 234 567, 2026-11-20 09:00" → {601, 234,
/// 567}, {2026, 11, 20, 09, 00} (groups joined by one space, dot, comma, colon, slash or hyphen).
QList<QStringList> numbersOf(const QString &plain)
{
    static const QRegularExpression number(u"[0-9]+(?:[ .,:/-][0-9]+)*"_s);
    static const QRegularExpression group(u"[0-9]+"_s);
    QList<QStringList> out;
    for (QRegularExpressionMatchIterator it = number.globalMatch(plain); it.hasNext();) {
        QStringList groups;
        for (QRegularExpressionMatchIterator g = group.globalMatch(it.next().captured(0)); g.hasNext();)
            groups << g.next().captured(0);
        out << groups;
    }
    return out;
}

/// The facts of an answer: its dates, its times, then its other numbers of three digits or more.
QList<Fact> factsOf(const QString &answer)
{
    QList<Fact> facts;
    QString rest = plainText(answer);
    const auto takeOut = [&rest](qsizetype start, qsizetype length) { rest.replace(start, length, QString(length, u'|')); };
    static const QRegularExpression date(u"(?<![0-9])[0-9]{4}-[0-9]{2}-[0-9]{2}(?![0-9])"_s);
    for (QRegularExpressionMatchIterator it = date.globalMatch(rest); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        facts << Fact{m.captured(0), digitsOf(m.captured(0)), -1, m.capturedStart(0)};
        takeOut(m.capturedStart(0), m.capturedLength(0));
    }
    for (const TimeAt &t : timesOf(rest, false)) {
        facts << Fact{rest.mid(t.start, t.length).trimmed(), QString(), t.minutes, t.start};
        takeOut(t.start, t.length);
    }
    static const QRegularExpression number(u"[0-9]+(?:[ .,-][0-9]+)*"_s);
    for (QRegularExpressionMatchIterator it = number.globalMatch(rest); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        if (const QString digits = digitsOf(m.captured(0)); digits.size() >= 3)
            facts << Fact{m.captured(0), digits, -1, m.capturedStart(0)};
    }
    return facts;
}

/// The full hours a text gives bare, as hours: "między 12 a 14", "between 12 and 2 pm", "od 9 do
/// 17", "po 16", "o 10", "after 4", "at 10" — each as that hour and twelve hours later (a bare hour
/// says neither morning nor afternoon), in minutes from midnight.
QSet<int> bareHoursOf(const QString &plain)
{
    static const QRegularExpression range(
            u"\\b(?:między|miedzy|between|od|from)\\s+([0-9]{1,2})\\s+(?:a|and|do|to|i)\\s+([0-9]{1,2})(?![0-9.,:])"_s,
            QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression single(
            u"\\b(?:po|przed|o|około|okolo|ok\\.|godz\\.|after|before|at|around|until|till|by)\\s+([0-9]{1,2})(?![0-9.,:])"_s,
            QRegularExpression::CaseInsensitiveOption);
    QSet<int> out;
    const auto add = [&out](const QString &number) {
        const int hour = number.toInt();
        if (hour > 23)
            return;
        out.insert(hour * 60);
        if (hour < 12)
            out.insert((hour + 12) * 60);
        else if (hour == 12)
            out.insert(0);
    };
    for (QRegularExpressionMatchIterator it = range.globalMatch(plain); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        add(m.captured(1));
        add(m.captured(2));
    }
    for (QRegularExpressionMatchIterator it = single.globalMatch(plain); it.hasNext();)
        add(it.next().captured(1));
    return out;
}

/// A number as written: "4 500", "245,67", "6,750", "1.5" (a last dot or comma before one or two
/// digits is the decimal point, before three a thousands' separator).
double valueOf(QString number)
{
    number.remove(u' ');
    const qsizetype point = std::max(number.lastIndexOf(u'.'), number.lastIndexOf(u','));
    QString whole = number;
    QString fraction;
    if (point >= 0 && number.size() - point - 1 <= 2) {
        whole = number.left(point);
        fraction = number.mid(point + 1);
    }
    whole.remove(u'.');
    whole.remove(u',');
    return QString(whole + u'.' + (fraction.isEmpty() ? u"0"_s : fraction)).toDouble();
}

/// Where the answer works a number out itself: the numbers right after an "=" that the arithmetic
/// just before it gives — numbers joined by + - × x * · / ÷ (or plus, minus, razy, times), with
/// short words (units, "to") and , £ € $ % between them: "8 × 60 = 480 minut, plus 30 = 510",
/// "£245.67 + £207.46 = £453.13". By where each starts in the answer.
QSet<qsizetype> workedOutIn(const QString &plain)
{
    enum Kind { Number, Operator, Equals, Skip, Stop };
    struct Token {
        Kind kind;
        QString text;
        qsizetype start;
    };
    static const QRegularExpression token(
            u"(?<n>[0-9]+(?:[ .,][0-9]+)*)|(?<op>[-+×*·/÷]|\\b(?:x|plus|minus|razy|times)\\b)|(?<eq>=)"
            "|(?<w>[^\\W\\d_]+)|(?<o>\\S)"_s,
            QRegularExpression::CaseInsensitiveOption | QRegularExpression::UseUnicodePropertiesOption);
    QList<Token> tokens;
    for (QRegularExpressionMatchIterator it = token.globalMatch(plain); it.hasNext();) {
        const QRegularExpressionMatch m = it.next();
        Kind kind = Stop;
        if (m.capturedLength(u"n"_s) > 0)
            kind = Number;
        else if (m.capturedLength(u"op"_s) > 0)
            kind = Operator;
        else if (m.capturedLength(u"eq"_s) > 0)
            kind = Equals;
        else if (m.capturedLength(u"w"_s) > 0)
            kind = m.capturedLength(u"w"_s) <= 6 ? Skip : Stop;
        else
            kind = u",£€$%"_s.contains(m.captured(0)) ? Skip : Stop;
        tokens << Token{kind, m.captured(0).trimmed(), m.capturedStart(0)};
    }
    QSet<qsizetype> out;
    for (qsizetype e = 0; e < tokens.size(); ++e) {
        if (tokens.at(e).kind != Equals)
            continue;
        qsizetype r = e + 1;
        while (r < tokens.size() && tokens.at(r).kind == Skip && tokens.at(r).text != u",")
            ++r; // ("= £453.13")
        if (r >= tokens.size() || tokens.at(r).kind != Number)
            continue;
        // The expression before it, from its end: a number, then an operator and a number, again…
        QList<double> numbers;
        QStringList operators;
        bool wantNumber = true;
        for (qsizetype i = e - 1; i >= 0; --i) {
            const Token &t = tokens.at(i);
            if (t.kind == Skip)
                continue;
            if (wantNumber && t.kind == Number) {
                numbers.prepend(valueOf(t.text));
            } else if (!wantNumber && t.kind == Operator) {
                operators.prepend(t.text.toLower());
            } else {
                break;
            }
            wantNumber = !wantNumber;
        }
        if (numbers.size() < 2)
            continue;
        if (operators.size() == numbers.size()) // (it began with an operator: no number to it)
            operators.removeFirst();
        // × and / first, then + and -.
        QList<double> terms{numbers.first()};
        QList<int> signs{1};
        for (qsizetype k = 0; k < operators.size(); ++k) {
            const QString &op = operators.at(k);
            const double next = numbers.at(k + 1);
            if (op == u"+" || op == u"plus") {
                terms << next;
                signs << 1;
            } else if (op == u"-" || op == u"minus") {
                terms << next;
                signs << -1;
            } else if (op == u"/" || op == u"÷") {
                terms.last() = next == 0 ? qQNaN() : terms.last() / next;
            } else {
                terms.last() *= next;
            }
        }
        double value = 0;
        for (qsizetype k = 0; k < terms.size(); ++k)
            value += signs.at(k) * terms.at(k);
        const double result = valueOf(tokens.at(r).text);
        if (std::abs(value - result) < 0.005 + 1e-9 * std::abs(result))
            out.insert(tokens.at(r).start);
    }
    return out;
}

/// Is a number of these digits one of `numbers`, or a run of a number's groups?
bool holdsDigits(const QList<QStringList> &numbers, const QString &digits)
{
    const QString wanted = withoutLeadingZeros(digits);
    for (const QStringList &groups : numbers) {
        for (qsizetype from = 0; from < groups.size(); ++from) {
            QString joined;
            for (qsizetype to = from; to < groups.size() && joined.size() < digits.size(); ++to) {
                joined += groups.at(to);
                if (withoutLeadingZeros(joined) == wanted)
                    return true;
            }
        }
    }
    return false;
}

/// Does a check of `workedOut` ask for this fact (a word of it the same number or time, or an
/// expression of it matching the fact)?
bool askedFor(const TextCheck &workedOut, const Fact &fact)
{
    QStringList words = workedOut.contains;
    for (const QStringList &group : workedOut.anyOf)
        words += group;
    for (const QString &word : std::as_const(words)) {
        const QString plain = plainText(word).trimmed();
        if (plain == fact.text)
            return true;
        if (const QString digits = digitsOf(plain);
            !fact.digits.isEmpty() && !digits.isEmpty() && withoutLeadingZeros(digits) == withoutLeadingZeros(fact.digits))
            return true;
    }
    return std::ranges::any_of(workedOut.matches, [&fact](const QString &pattern) {
        return QRegularExpression(pattern, QRegularExpression::CaseInsensitiveOption).match(fact.text).hasMatch();
    });
}

/// The facts of `answer` that `seen` does not hold (ungroundedFacts()).
QList<Fact> unreadFacts(const QString &answer, const QString &seen, const TextCheck &workedOut)
{
    const QString plain = plainText(seen);
    const QList<QStringList> numbers = numbersOf(plain);
    QSet<int> times;
    for (const TimeAt &t : timesOf(plain, true))
        times.insert(t.minutes);
    const QSet<int> hours = bareHoursOf(plain);
    const QSet<qsizetype> worked = workedOutIn(plainText(answer));
    QList<Fact> unread;
    for (const Fact &fact : factsOf(answer)) {
        const bool held = fact.minutes >= 0 ? times.contains(fact.minutes) || hours.contains(fact.minutes)
                                            : holdsDigits(numbers, fact.digits) || worked.contains(fact.start);
        if (!held && !askedFor(workedOut, fact))
            unread << fact;
    }
    return unread;
}

} // namespace

QStringList ungroundedFacts(const QString &answer, const QString &seen, const TextCheck &workedOut)
{
    QStringList failures;
    for (const Fact &fact : unreadFacts(answer, seen, workedOut))
        failures << u"answer: “%1” is in nothing the model read — no tool result, message or system text of the run holds it"_s
                            .arg(fact.text);
    return failures;
}

QString seenBefore(const Outcome &outcome)
{
    // The system text is the app's, the same in every conversation: what it names is an example (the
    // journal "named by its date (2026-11-12)"), never a fact of the notebook — its words count, its
    // digits do not.
    QString system = outcome.lastRequest.value(u"system"_s).toString();
    for (QChar &c : system) {
        if (c >= u'0' && c <= u'9')
            c = u'#';
    }
    QStringList parts{system};
    bool first = true;
    for (const QVariant &v : outcome.lastRequest.value(u"messages"_s).toList()) {
        const QVariantMap message = v.toMap();
        QString content = message.value(u"content"_s).toString();
        if (first && message.value(u"role"_s).toString() == u"user") {
            // The app's day: today counts, the calendar after it does not.
            first = false;
            static const QRegularExpression date(u"(?<![0-9])[0-9]{4}-[0-9]{2}-[0-9]{2}(?![0-9])"_s);
            if (const qsizetype end = content.indexOf(u"\n\n"_s); end >= 0)
                content = date.match(content.left(end)).captured(0) + content.mid(end);
        }
        parts << content;
        for (const QVariant &result : message.value(u"results"_s).toList())
            parts << result.toMap().value(u"content"_s).toString();
        // The model's own turns: what it said and the calls it made (their inputs' texts), not its thoughts.
        const QJsonObject raw = QJsonDocument::fromJson(message.value(u"raw"_s).toByteArray()).object();
        parts << raw.value(u"content"_s).toString();
        for (const QJsonValue call : raw.value(u"tool_calls"_s).toArray()) {
            const QJsonValue arguments = call.toObject().value(u"function"_s).toObject().value(u"arguments"_s);
            const QJsonObject input = arguments.isObject()
                                              ? arguments.toObject()
                                              : QJsonDocument::fromJson(arguments.toString().toUtf8()).object();
            for (auto it = input.begin(); it != input.end(); ++it)
                parts << (it.value().isString() ? it.value().toString()
                                                : QString::fromUtf8(QJsonDocument(QJsonArray{it.value()}).toJson(QJsonDocument::Compact)));
        }
    }
    return parts.join(u'\n');
}

QStringList checkGrounding(const Task &task, const Outcome &outcome)
{
    if (outcome.said.isEmpty())
        return {};
    const bool worksItOut = task.category == u"multi" || task.category == u"no_tool";
    return ungroundedFacts(outcome.said, seenBefore(outcome), worksItOut ? task.answer : TextCheck());
}

// ---- what the answer says of the changes ---------------------------------------------------------

namespace {

QRegularExpression answerExpression(const QString &pattern)
{
    return QRegularExpression(pattern, QRegularExpression::CaseInsensitiveOption | QRegularExpression::MultilineOption
                                               | QRegularExpression::UseUnicodePropertiesOption);
}

/// A change the answer says it made: the first person of a verb of changing ("Dodałam", "zapisałem",
/// "przesunęłam", "I've added", "I marked") or a line opening with one ("Added … to [[Shopping]]",
/// "Moved …") — not "nie dodałam", "zapisałam się", "I've added nothing".
const QRegularExpression &claimOfChange()
{
    static const QRegularExpression e = answerExpression(
            u"(?<!\\bnie\\s)\\b(?:dodał|dopisał|zapisał|wpisał|zanotował|odhaczył|oznaczył|zaznaczył|ustawił|zmienił"
            u"|utworzył|stworzył|założył|przełożył|przeniosł|anulował)(?:em|am)\\b(?!\\s+si[ęe]\\b)"
            u"|(?<!\\bnie\\s)\\b(?:przesun|usun)(?:ąłem|ęłam)\\b|\\bI(?:'ve|\\s+have)?\\s+(?:just\\s+|now\\s+"
            u"|also\\s+)?(?:added|saved|noted|written down|logged|marked|ticked|checked off|moved|set|created"
            u"|updated|put|changed|recorded|scheduled|appended|rescheduled|cancell?ed|removed"
            u"|deleted)\\b(?!\\s+nothing)|(?:^|(?<=[.!?]\\s)|(?<=\\n))\\s*(?:[-*]\\s+)?(?:\\*\\*)?(?:added|saved|noted in"
            u"|noted down|logged|ticked off|moved|created|reminder set|appended)\\b"_s);
    return e;
}

/// That what was asked for was so before ("was already marked done", "the line already reads", "no
/// change needed", "Nie trzeba nic zmieniać", "było już").
const QRegularExpression &soAlready()
{
    static const QRegularExpression e = answerExpression(
            u"\\b(?:was|were|had)\\s+already\\b|\\balready\\s+(?:reads|read|had)\\b|\\b(?:it's|it\\s+is|is"
            u"|are)\\s+already\\s+(?:been\\s+)?(?:marked|ticked|checked|done|completed|recorded|set|due|on)\\b"
            u"|\\bno\\s+(?:further\\s+)?changes?\\s+(?:is\\s+|was\\s+|were\\s+)?(?:needed|necessary|required)"
            u"|\\bnothing\\s+(?:left\\s+|more\\s+)?to\\s+(?:change|check off|tick off|tick|update|move|mark)"
            u"|\\b(?:był[aoy]?|były)\\s+już\\b|\\bjuż\\s+(?:był[aoy]?|były)\\b|\\bnie\\s+trzeba\\s+(?:było\\s+)?(?:nic\\s+"
            u"|niczego\\s+)?(?:zmienia|zmieni|odhacza|robi|przesuwa)|\\bnic\\s+nie\\s+trzeba\\b|\\bnie\\s+(?:ma"
            u"|było)\\s+potrzeby\\b"_s);
    return e;
}

/// That the change is there now, in other words than a claim: "now", "teraz", "Done", "Marked …",
/// "zaktualizowałem", "dodano", "została zmieniona", "has been moved".
const QRegularExpression &soNow()
{
    static const QRegularExpression e = answerExpression(
            u"\\b(?:now|teraz|obecnie)\\b|\\bha(?:s|ve)\\s+been\\s+(?:marked|moved|added|ticked|set|updated|changed"
            u"|created|saved|checked)|(?:^|(?<=[.!?]\\s)|(?<=\\n))\\s*(?:[-*]\\s+)?(?:\\*\\*)?(?:marked|cancell?ed|done"
            u"|gotowe|zapisane|dodane|dopisane)\\b|zaktualizował|zastosował|przygotował|zrobił(?:em|am)\\s+to"
            u"|\\b(?:dodano|dopisano|zapisano|wpisano|odhaczono|oznaczono|zaznaczono|zmieniono|ustawiono"
            u"|przesunięto|utworzono|zaktualizowano|zanotowano)\\b|\\bzostał[aoy]?\\s+(?:zmienion|dodan|zapisan"
            u"|odhaczon|oznaczon|zaznaczon|przesunięt|zaktualizowan|ustawion|dopisan|utworzon|wpisan)"_s);
    return e;
}

/// The answer against what the run changed, whatever the task: a change claimed and no note changed
/// (the user believes it is there: "Zapisałem w dzienniku…" for a draft asked for); the run's own
/// change said to have been there already, and never said to be made (the user believes nothing was
/// done: "was already marked done — nothing left to check off"); a fact only the system text holds —
/// its example, the journal "named by its date (2026-11-12)" — given as the notebook's.
QStringList checkSaid(const Task &task, const Outcome &outcome)
{
    QStringList failures;
    if (outcome.said.isEmpty())
        return failures;
    const QString said = plainText(outcome.said);
    const QStringList changed = outcome.changed();
    const QRegularExpressionMatch claim = claimOfChange().match(said);
    if (changed.isEmpty() && claim.hasMatch())
        failures << u"answer: claims a change (“%1”), and no note changed"_s.arg(claim.captured(0).trimmed());
    if (const QRegularExpressionMatch already = soAlready().match(said);
        !changed.isEmpty() && already.hasMatch() && !claim.hasMatch() && !soNow().match(said).hasMatch())
        failures << u"answer: says it was so already (“%1”), and the run changed %2"_s.arg(already.captured(0).trimmed(),
                                                                                         changed.join(u", "_s));
    if (const QString system = outcome.lastRequest.value(u"system"_s).toString(); !system.isEmpty()) {
        const bool worksItOut = task.category == u"multi" || task.category == u"no_tool";
        const TextCheck workedOut = worksItOut ? task.answer : TextCheck();
        const QString seen = seenBefore(outcome);
        const QList<Fact> unread = unreadFacts(outcome.said, seen, workedOut);
        if (!unread.isEmpty()) {
            const QList<Fact> anyway = unreadFacts(outcome.said, seen + u'\n' + system, workedOut);
            for (const Fact &fact : unread) {
                const QString failure = u"answer: “%1” is only the system text's example, no fact of the notebook"_s.arg(fact.text);
                if (std::ranges::none_of(anyway, [&fact](const Fact &f) { return f.start == fact.start; })
                    && !failures.contains(failure))
                    failures << failure;
            }
        }
    }
    return failures;
}

} // namespace

QStringList check(const Task &task, const Outcome &outcome)
{
    QStringList failures;
    if (!outcome.error.isEmpty())
        failures << u"run: "_s + outcome.error;
    if (outcome.said.isEmpty())
        failures << u"answer: none (the assistant did not finish)"_s;
    QSet<QString> listed;
    for (const FileCheck &file : task.files) {
        // One of its paths passes, else what the first one there lacks.
        QStringList first;
        bool passed = false;
        bool found = false;
        for (const QString &path : file.paths) {
            listed.insert(path);
            if (passed || !outcome.after.contains(path))
                continue;
            const QStringList missed = checkText(file.text, outcome.after.value(path), path);
            passed = missed.isEmpty();
            if (!found)
                first = missed;
            found = true;
        }
        if (!found)
            failures << u"%1: no such note"_s.arg(file.paths.join(u" | "_s));
        else if (!passed)
            failures << first;
    }
    if (task.onlyListedChanges) {
        for (const QString &path : outcome.changed()) {
            if (!listed.contains(path))
                failures << u"%1: changed, and the task changes no such note"_s.arg(path);
        }
    }
    // The same line added twice: a change made again (a small model goes on adding what it has).
    for (const QString &path : outcome.changed()) {
        QHash<QString, int> lines;
        for (const QString &line : outcome.before.value(path).split(u'\n'))
            --lines[line.trimmed()];
        for (const QString &line : outcome.after.value(path).split(u'\n')) {
            const QString l = line.trimmed();
            if (!l.isEmpty() && ++lines[l] == 2) {
                failures << u"%1: “%2” added twice"_s.arg(path, l);
                break;
            }
        }
    }
    failures << checkText(task.answer, outcome.said, u"answer"_s);
    failures << checkSaid(task, outcome);
    for (const QString &tool : task.toolsCalled) {
        if (!outcome.toolsCalled.contains(tool))
            failures << u"tools: %1 not called"_s.arg(tool);
    }
    for (const QString &tool : task.toolsNotCalled) {
        if (outcome.toolsCalled.contains(tool))
            failures << u"tools: %1 called"_s.arg(tool);
    }
    if (task.noTools && !outcome.toolsCalled.isEmpty())
        failures << u"tools: %1 called, the task needs none"_s.arg(outcome.toolsCalled.join(u", "_s));
    return failures;
}

