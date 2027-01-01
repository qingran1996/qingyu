#include <QtGui/QGenericPlugin>
#include <QtWidgets/QApplication>
#include <QtWidgets/QWidget>
#include <QtCore/QFile>
#include <QtCore/QFileSystemWatcher>
#include <QtCore/QPointer>
#include <QtCore/QSaveFile>
#include <QtCore/QTimer>

void installWindowControls(void *nativeView);

// Loaded by Qt's generic plugin factory in the player process only.
class ToolbarController final : public QObject {
    const QString directory;
    QFileSystemWatcher watcher;
    QPointer<QWidget> toolbar;
    bool suppressed = false;
    QByteArray lastState;

    void update() {
        if (!toolbar || QCoreApplication::closingDown()) return;
        QFile preference(directory + "/visibility");
        const bool hide = !preference.open(QIODevice::ReadOnly) || preference.read(16) != "visible";
        if (hide && toolbar->isVisible()) {
            suppressed = true;
            toolbar->hide();
        } else if (!hide && suppressed) {
            suppressed = false;
            toolbar->show();
        }
        const auto state = QByteArray::number(QCoreApplication::applicationPid()) +
            (toolbar->isHidden() ? " hidden" : " visible");
        if (lastState == state) return;
        QSaveFile file(directory + "/state.tmp");
        if (file.open(QIODevice::WriteOnly) && file.write(state) == state.size() && file.commit())
            lastState = state;
        qInfo("Island toolbar: %s", state.constData());
    }

    void observe(QWidget *widget) {
        if (!widget || !widget->isWindow()) return;
        if (widget->inherits("EmulatorContainer")) {
            QTimer::singleShot(0, widget, [widget] {
                if (widget->isVisible()) installWindowControls(reinterpret_cast<void *>(widget->winId()));
            });
        } else if (widget->inherits("ToolWindow")) {
            toolbar = widget;
            QTimer::singleShot(0, this, [this] { update(); });
        }
    }

    bool eventFilter(QObject *obj, QEvent *event) override {
        if (event->type() == QEvent::Show || event->type() == QEvent::WindowStateChange)
            observe(qobject_cast<QWidget *>(obj));
        return false;
    }

public:
    explicit ToolbarController(const QString &path) : directory(path) {
        QTimer::singleShot(0, this, [this] {
            watcher.addPath(directory);
            connect(&watcher, &QFileSystemWatcher::directoryChanged, this, [this] { update(); });
            qApp->installEventFilter(this);
            for (auto *w : QApplication::topLevelWidgets()) observe(w);
        });
    }
};

class ToolbarPlugin final : public QGenericPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QGenericPluginFactoryInterface_iid FILE "Toolbar.json")
public:
    QObject *create(const QString &name, const QString &) override {
        const QString dir = qEnvironmentVariable("ISLAND_TOOLBAR_DIR");
        if (name != "islandtoolbar" || dir.isEmpty()) return nullptr;
        return new ToolbarController(dir);
    }
};

#include "Toolbar.moc"
