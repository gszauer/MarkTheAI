// JSON-lines bridge for the pinned Brulion assistantbench outcome checker. AGPL-3.0.
#include <QtCore>
#include <algorithm>
#include <cmath>
#include <iostream>

using namespace Qt::StringLiterals;

namespace text {
// Brulion text/text.cpp foldKey uses this transformation per Unicode code point.
QString foldKey(const QString &input)
{
    QString result;
    for (char32_t cp : input.toUcs4()) {
        QString part = QString::fromUcs4(&cp, 1).toLower();
        part.replace(u'ł', u'l');
        for (auto ch : part.normalized(QString::NormalizationForm_D).toUcs4())
            if (!QChar::isMark(ch))
                result.append(QChar::fromUcs4(ch));
    }
    return result;
}
}

struct TextCheck {
    QStringList contains, notContains, matches, notMatches;
    QList<QStringList> anyOf;
};
struct FileCheck { QStringList paths; TextCheck text; };
struct Task {
    QString category;
    QList<FileCheck> files;
    TextCheck answer;
    QStringList toolsCalled, toolsNotCalled;
    bool noTools, onlyListedChanges;
};
struct Outcome {
    QString said, error;
    QStringList toolsCalled;
    QHash<QString, QString> before, after;
    QVariantMap lastRequest;
    QStringList changed() const;
};

#include "check.inc"

QStringList strings(const QJsonValue &value)
{
    return value.isString() ? QStringList{value.toString()} : value.toVariant().toStringList();
}

TextCheck textCheck(const QJsonObject &obj)
{
    TextCheck result{strings(obj["contains"]), strings(obj["notContains"]),
                     strings(obj["matches"]), strings(obj["notMatches"]), {}};
    for (auto group : obj["anyOf"].toArray())
        result.anyOf.append(strings(group));
    return result;
}

QHash<QString, QString> notebook(const QJsonObject &files)
{
    QHash<QString, QString> result;
    for (auto it = files.begin(); it != files.end(); ++it)
        result.insert(it.key(), it.value().toString());
    return result;
}

int main()
{
    for (std::string line; std::getline(std::cin, line);) {
        QJsonParseError error;
        auto obj = QJsonDocument::fromJson(QByteArray::fromStdString(line), &error).object();
        if (error.error != QJsonParseError::NoError || !obj.contains("expect"))
            return 1;
        auto expect = obj["expect"].toObject();
        Task task{obj["category"].toString(), {}, textCheck(expect["answer"].toObject()),
                  strings(expect["toolsCalled"]), strings(expect["toolsNotCalled"]),
                  expect["noTools"].toBool(false), expect["onlyListedChanges"].toBool(true)};
        for (auto value : expect["files"].toArray()) {
            auto file = value.toObject();
            task.files.append({strings(file["path"]), textCheck(file)});
        }
        Outcome outcome{obj["answer"].toString(), obj["error"].toString(), strings(obj["tools"]),
                        notebook(obj["before"].toObject()), notebook(obj["after"].toObject()),
                        obj["request"].toObject().toVariantMap()};
        QJsonObject result{{"id",obj["id"]}, {"failures",QJsonArray::fromStringList(check(task, outcome))},
                           {"grounding",QJsonArray::fromStringList(checkGrounding(task, outcome))},
                           {"changed",QJsonArray::fromStringList(outcome.changed())}};
        std::cout << QJsonDocument(result).toJson(QJsonDocument::Compact).toStdString() << '\n';
    }
}
