#include <QtGui/QGenericPlugin>
#include <QtGui/QKeyEvent>
#include <QtWidgets/QApplication>
#include <QtWidgets/QWidget>
#include <QtWidgets/QAbstractButton>
#include <QtCore/QProcess>
#include <QtCore/QElapsedTimer>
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

    // Android 15 may consume an idle volume tap solely to reveal the panel.
    // Observe audio state asynchronously. Only the local Qt button sends input.
    QElapsedTimer tap;
    unsigned generation = 0;
    QByteArray before;
    bool replaying = false;

    void sampleVolume(QPointer<QAbstractButton> button, bool after) {
        const auto serial = qEnvironmentVariable("ISLAND_SERIAL");
        const auto name = qgetenv("ISLAND_AVD_NAME");
        const auto sdk = qEnvironmentVariable("ANDROID_HOME");
        if (serial.isEmpty() || name.isEmpty() || sdk.isEmpty()) return;
        auto *read = new QProcess(this);
        connect(read, &QProcess::errorOccurred, read, &QObject::deleteLater);
        connect(read, &QProcess::finished, this, [this, read, button, name, after, id = generation](int code) {
            read->deleteLater();
            if (code || id != generation || !button || !button->isVisible() || tap.elapsed() > 1150) return;
            auto lines = read->readAllStandardOutput().trimmed().split('\n');
            if (lines.isEmpty() || lines.takeFirst().trimmed() != name) return;
            QByteArray streams;
            bool panel = false;
            for (const auto &line : lines) {
                if (line.contains("mVolumeController=")) {
                    panel = line.contains(after ? "mVisible=true" : "mVisible=false");
                } else {
                    streams += line + '\n';
                }
            }
            if (!panel || streams.count("streamVolume:") < 4 || !streams.contains("Muted:")) return;
            if (!after) {
                if (button->isDown()) before = streams;
            } else if (!before.isEmpty() && streams == before && !button->isDown()) {
                replaying = true;
                button->click();
                replaying = false;
            }
        });
        QTimer::singleShot(400, read, [read] { read->kill(); });
        read->start(sdk + "/platform-tools/adb", {"-s", serial, "shell",
            "getprop ro.boot.qemu.avd_name; dumpsys audio | grep -E 'mVolumeController=|streamVolume:|Muted:'"});
    }

    void watchVolume(QAbstractButton *button) {
        if (!button) return;
        connect(button, &QAbstractButton::pressed, this, [this, button] {
            if (replaying) return;
            ++generation;
            before.clear();
            const bool idle = !tap.isValid() || tap.elapsed() > 800;
            tap.start();
            if (idle) sampleVolume(button, false);
        });
        connect(button, &QAbstractButton::clicked, this, [this, button] {
            if (replaying || before.isEmpty() || tap.elapsed() > 350) return;
            // A second press within Android's initial suppression interval is lost too.
            QTimer::singleShot(600, this, [this, target = QPointer<QAbstractButton>(button), id = generation] {
                if (target && generation == id && tap.elapsed() <= 1050) sampleVolume(target, true);
            });
        });
    }

    bool wantsHidden() const {
        QFile preference(directory + "/visibility");
        return !preference.open(QIODevice::ReadOnly) || preference.read(16) != "visible";
    }

    void update() {
        if (!toolbar || QCoreApplication::closingDown()) return;
        const bool hide = wantsHidden();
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
            if (toolbar != widget) {
                toolbar = widget;
                watchVolume(widget->findChild<QAbstractButton *>("volume_up_button"));
                watchVolume(widget->findChild<QAbstractButton *>("volume_down_button"));
            }
            QTimer::singleShot(0, this, [this] { update(); });
        }
    }

    bool eventFilter(QObject *obj, QEvent *event) override {
        if (toolbar && (event->type() == QEvent::KeyPress || event->type() == QEvent::KeyRelease)) {
            auto *key = static_cast<QKeyEvent *>(event);
            auto *widget = qobject_cast<QWidget *>(obj);
            // Qt maps Command to ControlModifier on macOS. Leave dialogs alone.
            if (widget && key->key() == Qt::Key_T &&
                key->modifiers() == (Qt::ControlModifier | Qt::AltModifier) &&
                (widget->window() == toolbar || widget->window()->inherits("EmulatorContainer"))) {
                if (event->type() == QEvent::KeyPress && !key->isAutoRepeat()) {
                    QSaveFile file(directory + "/visibility");
                    const QByteArray value = wantsHidden() ? "visible" : "hidden";
                    if (file.open(QIODevice::WriteOnly) && file.write(value) == value.size() && file.commit())
                        update();
                    else
                        qWarning("Island toolbar: cannot save visibility");
                }
                return true;
            }
        }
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
