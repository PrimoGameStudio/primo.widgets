#pragma once

#include <QQuickPaintedItem>
#include <QColor>
#include <QFont>
#include <QTimer>
#include <QImage>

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
int pty_open(int *master_fd, int *slave_fd, pid_t *pid, char *const argv[]);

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
  Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)
  // Workspace-hidden panes keep the PTY alive but stop rendering and input.
  Q_PROPERTY(bool suspended READ isSuspended WRITE setSuspended NOTIFY suspendedChanged)
  Q_PROPERTY(bool focused READ isFocused NOTIFY focusedChanged)
  Q_PROPERTY(int cols READ cols NOTIFY geometryChangedSignal)
  Q_PROPERTY(int rows READ rows NOTIFY geometryChangedSignal)
  Q_PROPERTY(QString lastError READ lastError NOTIFY errorChanged)
  // Title reported by OSC 0/2, or a shortened OSC 7 working directory.
  Q_PROPERTY(QString title READ title NOTIFY titleChanged)
  Q_PROPERTY(bool processRunning READ isProcessRunning NOTIFY processRunningChanged)
  Q_PROPERTY(int cursorStyle READ cursorStyle WRITE setCursorStyle NOTIFY themeChanged)
  Q_PROPERTY(bool cursorBlink READ cursorBlink WRITE setCursorBlink NOTIFY themeChanged)
  // Treat an `exit` command line as a clear-screen request instead of exiting.
  Q_PROPERTY(bool exitClearsScreen READ exitClearsScreen WRITE setExitClearsScreen
               NOTIFY exitClearsScreenChanged)
  Q_PROPERTY(qreal lineHeight READ lineHeight WRITE setLineHeight NOTIFY themeChanged)
  Q_PROPERTY(int padding READ padding WRITE setPadding NOTIFY themeChanged)
  Q_PROPERTY(int exitCode READ exitCode NOTIFY exitCodeChanged)
  // Scrollback viewport position (rows scrolled up from the bottom, 0 = at bottom).
  Q_PROPERTY(int scrollOffset READ scrollOffset NOTIFY scrollOffsetChanged)
  // Maximum scrollback rows available (total - viewport height).
  Q_PROPERTY(int scrollMax READ scrollMax NOTIFY scrollMaxChanged)
  // True when new PTY output arrived while the viewport is scrolled up.
  Q_PROPERTY(bool newOutputPending READ newOutputPending NOTIFY newOutputPendingChanged)
  // True when a non-empty text selection is active.
  Q_PROPERTY(bool hasSelection READ hasSelection NOTIFY selectionChanged)
  // Find-in-terminal: whether a search needle is currently set.
  Q_PROPERTY(bool searchActive READ searchActive NOTIFY searchChanged)
  // Find-in-terminal: total matches on the active screen (incl. scrollback).
  Q_PROPERTY(int searchTotalMatches READ searchTotalMatches NOTIFY searchChanged)
  // Find-in-terminal: index of the selected match (newest=0).
  Q_PROPERTY(int searchSelectedIndex READ searchSelectedIndex NOTIFY searchChanged)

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

  bool isEnabled() const { return m_enabled; }
  void setEnabled(bool enabled);

  bool isSuspended() const { return m_suspended; }
  void setSuspended(bool suspended);

  bool isFocused() const { return m_focused; }

  int cols() const { return m_cols; }
  int rows() const { return m_rows; }

  QString lastError() const { return m_lastError; }
  QString title() const { return m_title; }
  bool isProcessRunning() const { return m_processRunning; }

  int cursorStyle() const { return m_cursorStyle; }
  void setCursorStyle(int style);
  bool cursorBlink() const { return m_cursorBlink; }
  void setCursorBlink(bool blink);
  bool exitClearsScreen() const { return m_exitClearsScreen; }
  void setExitClearsScreen(bool enabled);
  qreal lineHeight() const { return m_lineHeight; }
  void setLineHeight(qreal height);
  int padding() const { return m_padding; }
  void setPadding(int padding);

signals:
  void shellChanged();
  void themeChanged();
  void enabledChanged();
  void suspendedChanged();
  void exitClearsScreenChanged();
  void focusedChanged();
  void geometryChangedSignal();
  void errorChanged();
  void titleChanged();
  void processRunningChanged();
  void copied(const QString &text);
  void exitCodeChanged();
  void scrollOffsetChanged();
  void scrollMaxChanged();
  void newOutputPendingChanged();
  void selectionChanged();
  void searchChanged();
  // Emitted when the user presses Ctrl+F while the pane has focus.
  void findRequested();
  // Emitted when the user presses Ctrl+Shift+N while the pane has focus.
  void newTabRequested();
  // Emitted for Ctrl+Shift+D / Ctrl+Shift+E.
  void splitRequested(const QString &direction);
  // Emitted for Ctrl+Shift+W.
  void closePaneRequested();

public slots:
  // Input - called from QML (key events flow through keyPressEvent/
  // keyReleaseEvent overrides, not these slots).
  // Find-in-terminal
  void setSearchNeedle(const QString &needle);
  void searchNext();
  void searchPrev();
  void clearSearch();
  void mousePress(qreal x, qreal y, int button, int mods);
  void mouseRelease(qreal x, qreal y, int button, int mods);
  void mouseMove(qreal x, qreal y, int buttons, int mods);
  void mouseWheel(qreal x, qreal y, qreal deltaX, qreal deltaY);
  void pasteText(const QString &text);
  void copySelection();
  void focusIn();
  void focusOut();

  // Lifecycle
  void start();
  void stop();
  void restart();
  void onCursorBlink();

  // Scrollback
  void scrollViewport(int deltaRows); // positive = down, negative = up
  void scrollToBottom();
  void scrollToOffset(int offset); // absolute row offset from the top of scrollback
  int scrollOffset() const { return m_scrollOffset; }
  int scrollMax() const;
  bool newOutputPending() const { return m_newOutputPending; }
  bool hasSelection() const { return m_selecting; }
  // Find-in-terminal accessors
  bool searchActive() const { return m_searchActive; }
  int searchTotalMatches() const { return m_searchTotalMatches; }
  int searchSelectedIndex() const { return m_searchSelectedIndex; }

  // Reset the terminal to its initial state (RIS / ESC c).
  Q_INVOKABLE void reset();

  // Exit status of the last shell process (-1 = still running / unknown).
  int exitCode() const { return m_exitCode; }

  // Bell (BEL) visual feedback.
  void bellFlash();

protected:
  void paint(QPainter *painter) override;
  void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
  bool event(QEvent *event) override;
  void keyPressEvent(QKeyEvent *event) override;
  void keyReleaseEvent(QKeyEvent *event) override;

private:
  // Members
  QString m_shell;
  QString m_fontFamily;
  QFont m_font;
  QFont m_styleFonts[4]; // index = bold (1) | italic (2)
  qreal m_fontSize;
  QColor m_foreground;
  QColor m_background;
  bool m_enabled;
  bool m_suspended = false;
  bool m_focused;
  QString m_lastError;
  QString m_title;
  bool m_processRunning;

  int m_cursorStyle = -1; // -1 = follow terminal DECSCUSR
  bool m_cursorBlink = true;
  bool m_exitClearsScreen = true;
  // Unmodified characters typed at the current prompt, used only to recognize
  // a literal `exit` command line when Enter is pressed.
  QString m_typedLine;
  qreal m_lineHeight = 1.0;
  int m_padding = 8;

  int m_cols;
  int m_rows;
  qreal m_cellWidth;
  qreal m_cellHeight;
  // Text metrics shared by glyphs and decorations, computed once per
  // font/geometry change so they stay aligned at any line height.
  qreal m_textBaselineOffset = 0;
  qreal m_textAscent = 0;

  // Local selection state
  bool m_selecting = false;
  uint16_t m_anchorCol = 0;
  uint32_t m_anchorRow = 0;
  GhosttyGridRef m_anchorRef = {};
  int m_clickCount = 1;
  qint64 m_lastPressMs = 0;

  // Cursor blink phase (toggled by m_cursorTimer)
  bool m_cursorPhase = true;
  QTimer m_cursorTimer;

  // Bell visual flash (BEL character received).
  QTimer m_bellTimer;
  bool m_bellFlash = false;

  // Find-in-terminal state
  GhosttySearch m_search = nullptr;
  QTimer m_searchFeedTimer;
  bool m_searchActive = false;
  int m_searchTotalMatches = 0;
  int m_searchSelectedIndex = 0;
  QString m_searchNeedle;

  // Cached framebuffer: only dirty rows are redrawn into it each frame, then
  // it is blitted to the item. Keeps text from being erased between frames.
  QImage m_frame;
  bool m_forceFullRedraw = false;

  // Scrollback: number of rows the viewport has been scrolled up from the
  // bottom (0 = at the bottom). Maintained via ghostty_terminal_scroll_viewport.
  // Written on the GUI thread, sampled by the PTY reader thread.
  std::atomic<int> m_scrollOffset{0};
  // True when new PTY output arrived while the viewport is scrolled up.
  std::atomic<bool> m_newOutputPending{false};
  // Exit status of the last shell process: >=0 exit code, <0 = -signal, -1 = unknown/still running.
  int m_exitCode = -1;

  int m_ptyMasterFd;
  pid_t m_ptyPid;
  std::atomic<bool> m_running;
  std::thread m_readerThread;
  std::mutex m_ptyMutex;
  // Coalesces repaint requests from the reader thread.
  std::atomic<bool> m_updatePending{false};
  // Serializes access to m_terminal between the PTY reader thread and the
  // GUI thread (paint, resize, input encoders). Mutable so const observers
  // (e.g. linkUriAt) can take it briefly for a consistent read.
  mutable std::recursive_mutex m_terminalMutex;

  // libghostty-vt handles
  GhosttyTerminal m_terminal;
  GhosttyRenderState m_renderState;
  GhosttyKeyEncoder m_keyEncoder;
  GhosttyMouseEncoder m_mouseEncoder;
  GhosttySelectionGesture m_selectionGesture = nullptr;

private:
  // PTY + terminal state
  void ptyReaderLoop();
  void ptyWrite(const char *data, size_t len);
  void resizeTerminal(int cols, int rows);
  void updateCellGeometry();
  void updateMouseEncoderSize();
  void clearError();
  void setError(const QString &err);
  QFont terminalFont() const;
  void clearScreenLocal();
  void updateCursorTimer();
  void trackTypedLine(int key, const QString &text, int mods);
  void clearTypedLine();
  bool terminalInAlternateScreen() const;

  // Input encoding
  void encodeKey(int key, const QString &text, int mods, bool pressed);
  void encodeFocus(bool gained);
  void encodeMouse(int action, int button, qreal x, qreal y, int mods);

  // Local text selection
  void beginSelection(qreal x, qreal y, int clickCount);
  void dragSelection(qreal x, qreal y);
  void endSelection();
  bool cellAt(qreal x, qreal y, uint16_t *col, uint32_t *row) const;
  void setProcessRunning(bool running);

  // New-output tracking: mark pending output when scrolled up, clear on scroll
  // to bottom or keypress.
  void markNewOutput();
  void clearNewOutput();

  // Scrollback / rendering helpers
  void installTerminalCallbacks();
  static void bellCallback(GhosttyTerminal terminal, void *userdata);
  // Used for both the title (OSC 0/2) and pwd (OSC 7) callbacks.
  static void terminalMetadataCallback(GhosttyTerminal terminal, void *userdata);
  void refreshTitle();                // rebuild m_title on the GUI thread
  void driveSearch();                 // feed + tick the search once
  void updateSearchFromState();       // refresh QML-exposed search state
  qreal scrollOffsetMax() const;
  bool linkUriAt(qreal x, qreal y, QString *uri) const;
};
