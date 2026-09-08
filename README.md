# LawMaticOOXML

Swift-пакет для работы с DOCX (Office Open XML) без Word и без потери исходного
пакета. Общий слой для приложений LawMatic: редактор, генерация документов по
шаблонам, отчёты.

Выделен из `LawMaticWord-swiftUI` (`Packages/LawMaticOOXML`) с сохранением истории.

## Что умеет

| Модуль | Назначение |
|---|---|
| `OOXMLPackage` | Пакет DOCX по частям: чтение, замена частей, пересборка ZIP |
| `OOXMLDocumentXML` | `word/document.xml` как живое DOM-дерево (`XMLDocument`, `.nodePreserveAll`) с картой абзацев и текстовых слотов `w:t` |
| `OOXMLTable` | Таблицы: строки, ячейки, объединения, границы, заливка, ширины, повтор шапки |
| `OOXMLNumbering` | Нумерованные и маркированные списки, многоуровневые определения |
| `OOXMLHeaderFooter` | Колонтитулы всех вариантов: обычные, первой страницы, чётных |
| `OOXMLImage`, `OOXMLImageEditing` | Картинки DrawingML: чтение, вставка, обтекание, позиционирование |
| `OOXMLLayout` | Разметка: секции, поля, ориентация, колонки, сетка |
| `OOXMLEditorSnapshot` | Проекция в `NSAttributedString` и обратно для текстового редактора |
| `OOXMLCompatibility` | Отчёт о том, какие возможности файла поддержаны, а какие только сохраняются |

Ключевое свойство — **сохранность исходного пакета**: всё, что пакет не понимает
(сноски, формулы, исправления, Content Controls), переносится в результат без
изменений. Тесты называются «Lossless DOCX round trip».

## Требования

- macOS 13+, Swift 6.0
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) 0.9.20

Слой проекции в редактор использует AppKit. Если понадобится iOS, пакет
разделяется на ядро (Foundation) и проекцию (AppKit).

## Подключение

В Xcode: **File → Add Package Dependencies → Add Local…** и выбрать папку пакета,
либо в `Package.swift`:

```swift
dependencies: [
    .package(path: "../LawMaticOOXML")
]
```

## Проверка

```
swift build && swift test
```
