#pragma once

#include <QQuickPaintedItem>
#include <QColor>
#include <QFont>

#include <atomic>
#include <thread>
#include <mutex>

// Qt defines `emit` as a macro (empty), which collides with a struct
// member named `emit` in ghostty's selection.h/formatter.h. Undef it
// before including ghostty headers.
#ifdef emit
#  undef emit
#endif

extern "C" {
#include <ghostty/vt.h>
}

// Forward declarations for PTY
int pty_open(int *master_fd, int *slave_fd, pid_t *pid, const char *shell);

// Ghostty result helper
inline void ghostty_check(GhosttyResult r, const char *what) {
  if (r != GHOSTTY_SUCCESS) {
    qWarning("primo.widgets terminal: %s failed with ghostty result %d", what, (int)r);
  }
}

class TerminalItem : public QQuickPaintedItem {
  Q_OBJECT
  QML_ELEMENT

  Q_PROPERTY(QString shell READ shell WRITE setShell NOTIFY shellChanged)
  Q_PROPERTY(QString fontFamily READ fontFamily WRITE setFontFamily NOTIFY themeChanged)
  Q_PROPERTY(qreal fontSize READ fontSize WRITE setFontSize NOTIFY themeChanged)
  Q_PROPERTY(QColor foreground READ foreground WRITE setForeground NOTIFY themeChanged)
  Q_PROPERTY(QColor background READ background WRITE setBackground NOTIFY themeChanged)
  Q_PROPERTY(qreal opacity READ opacity WRITE setOpacity NOTIFY opacityChanged)
  Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)
  Q_PROPERTY(bool focused READ isFocused NOTIFY focusedChanged)
  Q_PROPERTY(int cols READ cols NOTIFY geometryChangedSignal)
  Q_PROPERTY(int rows READ rows NOTIFY geometryChangedSignal)
  Q_PROPERTY(QString lastError READ lastError NOTIFY errorChanged)

public:
  explicit TerminalItem(QQuickItem *parent = nullptr);
  ~TerminalItem() override;

  // Properties
  QString shell() const { return m_shell; }
  void setShell(const QString &shell);

  QString fontFamily() const { return m_fontFamily; }
  void setFontFamily(const QString &family);

  qreal fontSize() const { return m_fontSize; }
  void setFontSize(qreal size);

  QColor foreground() const { return m_foreground; }
  void setForeground(const QColor &color);

  QColor background() const { return m_background; }
  void setBackground(const QColor &color);

  qreal opacity() const { return m_opacity; }
  void setOpacity(qreal opacity);

  bool isEnabled() const { return m_enabled; }
  void setEnabled(bool enabled);

  bool isFocused() const { return m_focused; }

  int cols() const { return m_cols; }
  int rows() const { return m_rows; }

  QString lastError() const { return m_lastError; }

signals:
  void shellChanged();
  void themeChanged();
  void opacityChanged();
  void enabledChanged();
  void focusedChanged();
  void geometryChangedSignal();
  void errorChanged();
  void titleChanged(const QString &title);

public slots:
  // Input - called from QML
  void keyPress(int key, int mods, bool pressed, bool repeat);
  void keyRelease(int key, int mods, bool pressed);
  void mousePress(qreal x, qreal y, int button, int mods);
  void mouseRelease(qreal x, qreal y, int button, int mods);
  void mouseWheel(qreal x, qreal y, qreal deltaX, qreal deltaY);
  void pasteText(const QString &text);
  void focusIn();
  void focusOut();

  // Lifecycle
  void start();
  void stop();

protected:
  void paint(QPainter *painter) override;
  void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
  bool event(QEvent *event) override;
  void keyPressEvent(QKeyEvent *event) override;
  void keyReleaseEvent(QKeyEvent *event) override;

private:
  // PTY + terminal state
  void ptyReaderLoop();
  void ptyWrite(const char *data, size_t len);
  void resizeTerminal(int cols, int rows);
  void updateCellGeometry();
  void clearError();
  void setError(const QString &err);

  // Input encoding
  void encodeKey(int key, const QString &text, int mods, bool pressed);
  void encodeFocus(bool gained);

  // Members
  QString m_shell;
  QString m_fontFamily;
  QFont m_font;
  qreal m_fontSize;
  QColor m_foreground;
  QColor m_background;
  qreal m_opacity;
  bool m_enabled;
  bool m_focused;
  QString m_lastError;

  int m_cols;
  int m_rows;
  qreal m_cellWidth;
  qreal m_cellHeight;

  int m_ptyMasterFd;
  pid_t m_ptyPid;
  std::atomic<bool> m_running;
  std::thread m_readerThread;
  std::mutex m_ptyMutex;
  // Serializes access to m_terminal between the PTY reader thread and the
  // GUI thread (paint, resize, input encoders).
  std::mutex m_terminalMutex;

  // libghostty-vt handles
  GhosttyTerminal m_terminal;
  GhosttyRenderState m_renderState;
  GhosttyKeyEncoder m_keyEncoder;
  GhosttyMouseEncoder m_mouseEncoder;
};
