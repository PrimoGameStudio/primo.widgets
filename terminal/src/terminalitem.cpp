#include "terminalitem.h"

#include <QPainter>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QDebug>
#include <QWindow>
#include <QKeyEvent>
#include <QClipboard>
#include <QDesktopServices>
#include <QUrl>
#include <QDir>
#include <QDateTime>
#include <QSet>

#include <vector>
#include <cmath>

#include <unistd.h>
#include <stdlib.h>
#include <pty.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <signal.h>
#include <fcntl.h>
#include <cstring>
#include <cerrno>

#include <ghostty/vt/search.h>
#include <ghostty/vt/paste.h>
#include <ghostty/vt/modes.h>

// QProcess::splitCommand does not handle single quotes, which are common in
// shell command lines ("bash -c '...'"). Split on whitespace with both quote
// styles and backslash escapes instead.
static QStringList shellCommandArgs(const QString &command) {
  QStringList args;
  QString current;
  bool haveCurrent = false;
  QChar quote;
  bool escaped = false;
  for (QChar c : command) {
    if (escaped) {
      current += c;
      escaped = false;
      haveCurrent = true;
      continue;
    }
    if (c == QLatin1Char('\\') && quote != QLatin1Char('\'')) {
      escaped = true;
      continue;
    }
    if (!quote.isNull()) {
      if (c == quote) quote = QChar();
      else current += c;
      haveCurrent = true;
      continue;
    }
    if (c == QLatin1Char('\'') || c == QLatin1Char('"')) {
      quote = c;
      haveCurrent = true;
      continue;
    }
    if (c.isSpace()) {
      if (haveCurrent) {
        args << current;
        current.clear();
        haveCurrent = false;
      }
      continue;
    }
    current += c;
    haveCurrent = true;
  }
  if (haveCurrent) args << current;
  return args;
}

int pty_open(int *master_fd, int *slave_fd, pid_t *pid, char *const argv[]) {
  int mfd = posix_openpt(O_RDWR | O_NOCTTY);
  if (mfd < 0) return -1;
  if (grantpt(mfd) != 0 || unlockpt(mfd) != 0) { close(mfd); return -1; }

  *master_fd = mfd;
  *slave_fd = open(ptsname(mfd), O_RDWR);
  if (*slave_fd < 0) { close(mfd); return -1; }

  pid_t cpid = fork();
  if (cpid < 0) { close(mfd); close(*slave_fd); return -1; }

  if (cpid == 0) {
    // Child: slave side
    close(mfd);
    setsid();
    ioctl(*slave_fd, TIOCSCTTY, 1);
    dup2(*slave_fd, STDIN_FILENO);
    dup2(*slave_fd, STDOUT_FILENO);
    dup2(*slave_fd, STDERR_FILENO);
    if (*slave_fd > STDERR_FILENO) close(*slave_fd);
    // Set TERM so programs like `clear` can look up terminfo capabilities.
    setenv("TERM", "xterm-256color", 1);
    execvp(argv[0], argv);
    _exit(127);
  }

  // Parent: keep master only
  close(*slave_fd);
  *slave_fd = -1;
  *pid = cpid;
  return 0;
}

TerminalItem::TerminalItem(QQuickItem *parent)
  : QQuickPaintedItem(parent)
  , m_shell(QString::fromLocal8Bit(getenv("SHELL") ? getenv("SHELL") : "/bin/bash"))
  , m_font("monospace", 12)
  , m_fontFamily("monospace")
  , m_fontSize(12.0)
  , m_foreground(QColor("#cdd6f4"))
  , m_background(QColor("#1e1e2e"))
  , m_enabled(false)
  , m_focused(false)
  , m_processRunning(false)
  , m_cols(0)
  , m_rows(0)
  , m_cellWidth(0)
  , m_cellHeight(0)
  , m_ptyMasterFd(-1)
  , m_ptyPid(-1)
  , m_running(false)
  , m_terminal(nullptr)
  , m_renderState(nullptr)
  , m_keyEncoder(nullptr)
  , m_mouseEncoder(nullptr)
{
  setAcceptedMouseButtons(Qt::AllButtons);
  setFlag(ItemIsFocusScope, true);

  GhosttyResult r;
  r = ghostty_terminal_new(nullptr, &m_terminal, 80, 24);
  ghostty_check(r, "ghostty_terminal_new");

  r = ghostty_render_state_new(nullptr, &m_renderState);
  ghostty_check(r, "ghostty_render_state_new");

  r = ghostty_key_encoder_new(nullptr, &m_keyEncoder);
  ghostty_check(r, "ghostty_key_encoder_new");

  r = ghostty_mouse_encoder_new(nullptr, &m_mouseEncoder);
  ghostty_check(r, "ghostty_mouse_encoder_new");

  r = ghostty_selection_gesture_new(nullptr, &m_selectionGesture);
  ghostty_check(r, "ghostty_selection_gesture_new");

  m_cursorTimer.setInterval(500);
  connect(&m_cursorTimer, &QTimer::timeout, this, &TerminalItem::onCursorBlink);

  m_bellTimer.setSingleShot(true);
  m_bellTimer.setInterval(120);
  connect(&m_bellTimer, &QTimer::timeout, this, [this]() {
    m_bellFlash = false;
    update();
  });

  m_searchFeedTimer.setInterval(50);
  connect(&m_searchFeedTimer, &QTimer::timeout, this, &TerminalItem::driveSearch);

  r = ghostty_search_new(nullptr, &m_search, m_terminal);
  ghostty_check(r, "ghostty_search_new");

  installTerminalCallbacks();

  connect(this, &TerminalItem::enabledChanged, this, [this]() {
    if (m_enabled) start();
    else stop();
  });

  // Populate m_styleFonts before the first paint.
  updateCellGeometry();
}

TerminalItem::~TerminalItem() {
  stop();
  if (m_search) ghostty_search_free(m_search);
  if (m_terminal) ghostty_terminal_free(m_terminal);
  if (m_renderState) ghostty_render_state_free(m_renderState);
  if (m_keyEncoder) ghostty_key_encoder_free(m_keyEncoder);
  if (m_mouseEncoder) ghostty_mouse_encoder_free(m_mouseEncoder);
  if (m_selectionGesture) ghostty_selection_gesture_free(m_selectionGesture, m_terminal);
}

void TerminalItem::setShell(const QString &shell) {
  if (m_shell == shell) return;
  m_shell = shell;
  shellChanged();
}

QFont TerminalItem::terminalFont() const {
  QFont font(m_fontFamily);
  // Keep the configured family first, then let Qt fall back to installed
  // monospace/symbol/emoji faces so box drawing, icons and emoji don't turn
  // into tofu when the chosen family lacks them.
  font.setFamilies({m_fontFamily,
                    QStringLiteral("DejaVu Sans Mono"),
                    QStringLiteral("Noto Sans Mono"),
                    QStringLiteral("Noto Sans Symbols"),
                    QStringLiteral("Noto Color Emoji")});
  // config.json documents fontSize in *pixels*, not points.
  font.setPixelSize(qMax(6, qRound(m_fontSize)));
  font.setStyleHint(QFont::Monospace, QFont::PreferDefault);
  return font;
}

void TerminalItem::setFontFamily(const QString &family) {
  if (m_fontFamily == family) return;
  m_fontFamily = family;
  m_font = terminalFont();
  m_forceFullRedraw = true;
  updateCellGeometry();
  themeChanged();
  update();
}

void TerminalItem::setFontSize(qreal size) {
  if (qFuzzyCompare(m_fontSize, size)) return;
  m_fontSize = size;
  m_font = terminalFont();
  m_forceFullRedraw = true;
  updateCellGeometry();
  themeChanged();
  update();
}

void TerminalItem::setCursorStyle(int style) {
  if (m_cursorStyle == style) return;
  m_cursorStyle = style;
  themeChanged();
  update();
}

void TerminalItem::setCursorBlink(bool blink) {
  if (m_cursorBlink == blink) return;
  m_cursorBlink = blink;
  m_cursorPhase = true;
  updateCursorTimer();
  themeChanged();
  update();
}

void TerminalItem::setExitClearsScreen(bool enabled) {
  if (m_exitClearsScreen == enabled) return;
  m_exitClearsScreen = enabled;
  clearTypedLine();
  exitClearsScreenChanged();
}

void TerminalItem::clearTypedLine() { m_typedLine.clear(); }

bool TerminalItem::terminalInAlternateScreen() const {
  if (!m_terminal) return false;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  GhosttyTerminalModeConfig cfg = {};
  cfg.mode = GHOSTTY_MODE_ALT_SCREEN;
  return ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MODE, &cfg) == GHOSTTY_SUCCESS
      && cfg.value;
}

void TerminalItem::trackTypedLine(int key, const QString &text, int mods) {
  // Shift is allowed (so "Exit" is tracked and simply won't match), but any
  // other modifier means this is a command/shortcut, not command-line text.
  if (mods & ~1) {
    clearTypedLine();
    return;
  }
  if (key == Qt::Key_Backspace) {
    if (!m_typedLine.isEmpty()) m_typedLine.chop(1);
    return;
  }
  if (key == Qt::Key_Return || key == Qt::Key_Enter) return; // decided by encodeKey

  static const QSet<int> lineBreakingKeys = {
    Qt::Key_Escape, Qt::Key_Tab, Qt::Key_Backtab, Qt::Key_Delete,
    Qt::Key_Left, Qt::Key_Right, Qt::Key_Up, Qt::Key_Down,
    Qt::Key_Home, Qt::Key_End, Qt::Key_PageUp, Qt::Key_PageDown,
    Qt::Key_Insert, Qt::Key_Pause, Qt::Key_Print
  };
  if (lineBreakingKeys.contains(key) || (key >= Qt::Key_F1 && key <= Qt::Key_F35)) {
    clearTypedLine();
    return;
  }

  const QByteArray utf8 = text.toUtf8();
  if (utf8.length() == 1 && (uchar)utf8.at(0) >= 0x20 && (uchar)utf8.at(0) != 0x7f) {
    if (m_typedLine.length() >= 256) m_typedLine.remove(0, m_typedLine.length() - 255);
    m_typedLine.append(text);
  } else {
    clearTypedLine();
  }
}

void TerminalItem::setLineHeight(qreal height) {
  if (qFuzzyCompare(m_lineHeight, height)) return;
  // Below 1.0 the cell is shorter than the font's ascent/descent box, so
  // neighbouring rows erase the tops and bottoms of glyphs. Clamp instead of
  // letting the multiplier produce clipped, broken-looking text.
  m_lineHeight = qBound(1.0, height, 3.0);
  m_forceFullRedraw = true;
  updateCellGeometry();
  themeChanged();
  update();
}

void TerminalItem::setPadding(int padding) {
  padding = qBound(0, padding, 64);
  if (m_padding == padding) return;
  m_padding = padding;
  m_forceFullRedraw = true;
  updateCellGeometry();
  updateMouseEncoderSize();
  themeChanged();
  update();
}

void TerminalItem::scrollViewport(int deltaRows) {
  if (!m_terminal) return;
  const qreal maxOff = scrollOffsetMax();
  const int oldOffset = m_scrollOffset;
  m_scrollOffset = (int)qBound<qreal>(0.0, (qreal)m_scrollOffset - deltaRows, maxOff);
  // Clamp the ghostty delta to the offset we actually moved, so repeated
  // scrolling past the ends cannot desynchronize the two positions.
  const int effectiveDelta = oldOffset - m_scrollOffset;
  if (effectiveDelta != 0) {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    GhosttyTerminalScrollViewport behavior = {};
    behavior.tag = GHOSTTY_SCROLL_VIEWPORT_DELTA;
    behavior.value.delta = (intptr_t)effectiveDelta;
    ghostty_terminal_scroll_viewport(m_terminal, behavior);
  }
  scrollOffsetChanged();
  scrollMaxChanged();
  if (m_scrollOffset == 0) clearNewOutput();
}

void TerminalItem::scrollToBottom() {
  if (!m_terminal) return;
  m_scrollOffset = 0;
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    GhosttyTerminalScrollViewport behavior = {};
    behavior.tag = GHOSTTY_SCROLL_VIEWPORT_BOTTOM;
    ghostty_terminal_scroll_viewport(m_terminal, behavior);
  }
  scrollOffsetChanged();
  scrollMaxChanged();
  clearNewOutput();
}

void TerminalItem::scrollToOffset(int offset) {
  if (!m_terminal) return;
  const int target = qBound(0, offset, scrollMax());
  if (target == m_scrollOffset) return;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  GhosttyTerminalScrollViewport behavior = {};
  behavior.tag = GHOSTTY_SCROLL_VIEWPORT_ROW;
  behavior.value.row = (size_t)target;
  ghostty_terminal_scroll_viewport(m_terminal, behavior);
  m_scrollOffset = target;
  scrollOffsetChanged();
  scrollMaxChanged();
  if (target == 0) clearNewOutput();
}

qreal TerminalItem::scrollOffsetMax() const {
  if (!m_terminal) return 0;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  GhosttyTerminalScrollbar sb = {};
  if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &sb) != GHOSTTY_SUCCESS)
    return 0;
  if (sb.total >= sb.len) return (qreal)(sb.total - sb.len);
  return 0;
}

int TerminalItem::scrollMax() const {
  return (int)scrollOffsetMax();
}

void TerminalItem::markNewOutput() {
  if (m_scrollOffset > 0 && !m_newOutputPending) {
    m_newOutputPending = true;
    newOutputPendingChanged();
  }
}

void TerminalItem::clearNewOutput() {
  if (m_newOutputPending) {
    m_newOutputPending = false;
    newOutputPendingChanged();
  }
}

void TerminalItem::bellFlash() {
  if (m_suspended) return;
  m_bellFlash = true;
  m_bellTimer.start();
  update();
}

void TerminalItem::reset() {
  if (!m_terminal) return;
  m_forceFullRedraw = true;
  ghostty_terminal_reset(m_terminal);
  m_scrollOffset = 0;
  m_newOutputPending = false;
  newOutputPendingChanged();
  scrollOffsetChanged();
  scrollMaxChanged();
  clearSearch();
  clearTypedLine();
  refreshTitle(); // RIS clears the reported title and working directory
  update();
}

void TerminalItem::setSearchNeedle(const QString &needle) {
  if (!m_terminal || !m_search) return;
  if (needle == m_searchNeedle) return;

  m_searchNeedle = needle;

  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  QByteArray needleUtf8 = needle.toUtf8();
  GhosttyString gstr = {reinterpret_cast<const uint8_t *>(needleUtf8.constData()),
                        static_cast<size_t>(needleUtf8.size())};
  ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_NEEDLE, &gstr);

  // Prefer scrolling so a newly found match is visible.
  GhosttySearchScroll scroll = GHOSTTY_SEARCH_SCROLL_IF_NEEDED;
  ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_SELECT_SCROLL, &scroll);

  m_searchFeedTimer.start();
  driveSearch();
  updateSearchFromState();
}

void TerminalItem::searchNext() {
  if (!m_terminal || !m_search || m_searchNeedle.isEmpty()) return;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_SELECT_NEXT, nullptr);
  driveSearch();
  updateSearchFromState();
}

void TerminalItem::searchPrev() {
  if (!m_terminal || !m_search || m_searchNeedle.isEmpty()) return;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_SELECT_PREV, nullptr);
  driveSearch();
  updateSearchFromState();
}

void TerminalItem::clearSearch() {
  if (!m_search) return;
  m_searchFeedTimer.stop();
  m_searchNeedle.clear();
  m_searchActive = false;
  m_searchTotalMatches = 0;
  m_searchSelectedIndex = 0;
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  GhosttyString empty = {nullptr, 0};
  ghostty_search_set(m_search, GHOSTTY_SEARCH_OPT_NEEDLE, &empty);
  updateSearchFromState();
  update();
}

void TerminalItem::driveSearch() {
  if (!m_search || m_searchNeedle.isEmpty()) return;
  GhosttySearchStatus status = GHOSTTY_SEARCH_STATUS_FEED_REQUIRED;
  // Feed first so the search sees the latest terminal state, then tick until
  // caught up or blocked on more feed. Each tick is bounded work.
  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  ghostty_search_feed(m_search);
  for (int i = 0; i < 8 && status == GHOSTTY_SEARCH_STATUS_FEED_REQUIRED; ++i) {
    ghostty_search_tick(m_search, &status);
  }
  // If still running, the timer will drive another tick next interval.
  if (status == GHOSTTY_SEARCH_STATUS_RUNNING) {
    m_searchFeedTimer.start();
  } else {
    m_searchFeedTimer.stop();
  }
  updateSearchFromState();
}

void TerminalItem::updateSearchFromState() {
  if (!m_search) return;
  bool wasActive = m_searchActive;
  bool wasTotalChanged = false;

  GhosttySearchStatus status = GHOSTTY_SEARCH_STATUS_COMPLETE;
  ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_STATUS, &status);
  m_searchActive = !m_searchNeedle.isEmpty() && status != GHOSTTY_SEARCH_STATUS_COMPLETE;

  size_t total = 0;
  if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total) == GHOSTTY_SUCCESS) {
    int newTotal = (int)total;
    if (m_searchTotalMatches != newTotal) {
      m_searchTotalMatches = newTotal;
      wasTotalChanged = true;
    }
  }

  size_t index = 0;
  if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS) {
    int newIndex = (int)index;
    if (m_searchSelectedIndex != newIndex) {
      m_searchSelectedIndex = newIndex;
      update(); // repaint to move highlight
    }
  }

  if (wasActive != m_searchActive || wasTotalChanged) {
    searchChanged();
  }
}

void TerminalItem::installTerminalCallbacks() {
  if (!m_terminal) return;
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_USERDATA, this);
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_BELL,
                       reinterpret_cast<const void *>(TerminalItem::bellCallback));
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED,
                       reinterpret_cast<const void *>(TerminalItem::terminalMetadataCallback));
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED,
                       reinterpret_cast<const void *>(TerminalItem::terminalMetadataCallback));
}

void TerminalItem::bellCallback(GhosttyTerminal terminal, void *userdata) {
  Q_UNUSED(terminal);
  auto *self = static_cast<TerminalItem *>(userdata);
  if (!self) return;
  // The callback fires on an arbitrary (terminal-internal) thread; marshal to
  // the GUI thread before touching Qt state.
  QMetaObject::invokeMethod(self, "bellFlash", Qt::QueuedConnection);
}

void TerminalItem::terminalMetadataCallback(GhosttyTerminal terminal, void *userdata) {
  Q_UNUSED(terminal);
  auto *self = static_cast<TerminalItem *>(userdata);
  if (!self) return;
  QMetaObject::invokeMethod(self, [self]() { self->refreshTitle(); }, Qt::QueuedConnection);
}

void TerminalItem::onCursorBlink() {
  m_cursorPhase = !m_cursorPhase;
  update();
}

void TerminalItem::setForeground(const QColor &color) {
  if (m_foreground == color) return;
  m_foreground = color;
  m_forceFullRedraw = true;
  themeChanged();
  update();
}

void TerminalItem::setBackground(const QColor &color) {
  if (m_background == color) return;
  m_background = color;
  m_forceFullRedraw = true;
  themeChanged();
  update();
}

void TerminalItem::setEnabled(bool enabled) {
  if (m_enabled == enabled) return;
  m_enabled = enabled;
  enabledChanged();
  updateCursorTimer();
}

void TerminalItem::setSuspended(bool suspended) {
  if (m_suspended == suspended) return;
  m_suspended = suspended;
  if (suspended) {
    m_cursorTimer.stop();
    m_bellTimer.stop();
    m_searchFeedTimer.stop();
    m_bellFlash = false;
  } else {
    // The PTY kept draining into the emulator while hidden; rebuild the whole
    // cached frame now that we can paint again.
    m_forceFullRedraw = true;
  }
  updateCursorTimer();
  suspendedChanged();
  update();
}

void TerminalItem::updateCursorTimer() {
  if (m_cursorBlink && m_running && m_enabled && !m_suspended && m_focused)
    m_cursorTimer.start();
  else
    m_cursorTimer.stop();
}

void TerminalItem::start() {
  if (m_running) return;
  // An empty `shell` property means "use $SHELL" (the documented default).
  // QML binds shell: "" because config.json uses "" for the default, which
  // clobbers the value read from $SHELL in the constructor — so resolve it
  // here at start time before deciding there is no shell.
  if (m_shell.isEmpty()) {
    m_shell = QString::fromLocal8Bit(getenv("SHELL") ? getenv("SHELL") : "/bin/bash");
  }
  if (m_shell.isEmpty()) { setError("no shell configured"); return; }

  clearError();

  if (width() > 0 && height() > 0) {
    updateCellGeometry();
  } else {
    m_cols = 80;
    m_rows = 24;
  }

  if (m_terminal) ghostty_terminal_free(m_terminal);
  GhosttyResult r = ghostty_terminal_new(nullptr, &m_terminal, m_cols, m_rows);
  if (r != GHOSTTY_SUCCESS) { setError("failed to create terminal"); return; }

  // The search is bound to the terminal; rebind it to the new one.
  if (m_search) ghostty_search_free(m_search);
  m_search = nullptr;
  r = ghostty_search_new(nullptr, &m_search, m_terminal);
  ghostty_check(r, "ghostty_search_new");
  clearSearch();

  // start() can run again after stop()/restart(): release the old encoders
  // before allocating replacements instead of leaking them.
  if (m_renderState) ghostty_render_state_free(m_renderState);
  if (m_keyEncoder) ghostty_key_encoder_free(m_keyEncoder);
  if (m_mouseEncoder) ghostty_mouse_encoder_free(m_mouseEncoder);
  m_renderState = nullptr;
  m_keyEncoder = nullptr;
  m_mouseEncoder = nullptr;
  ghostty_check(ghostty_render_state_new(nullptr, &m_renderState), "ghostty_render_state_new");
  ghostty_check(ghostty_key_encoder_new(nullptr, &m_keyEncoder), "ghostty_key_encoder_new");
  ghostty_check(ghostty_mouse_encoder_new(nullptr, &m_mouseEncoder), "ghostty_mouse_encoder_new");

  // `shell` is a command line, not just a path ("bash -l" is valid).
  const QStringList shellArgs = shellCommandArgs(m_shell);
  if (shellArgs.isEmpty()) { setError("no shell configured"); return; }
  std::vector<QByteArray> shellArgBytes;
  shellArgBytes.reserve(shellArgs.size());
  for (const QString &arg : shellArgs) shellArgBytes.push_back(arg.toLocal8Bit());
  std::vector<char *> argv;
  argv.reserve(shellArgBytes.size() + 1);
  for (QByteArray &arg : shellArgBytes) argv.push_back(arg.data());
  argv.push_back(nullptr);

  int slave_fd = -1;
  if (pty_open(&m_ptyMasterFd, &slave_fd, &m_ptyPid, argv.data()) != 0) {
    setError(QString("failed to open PTY: %1").arg(strerror(errno)));
    return;
  }

  struct winsize ws;
  ws.ws_row = m_rows;
  ws.ws_col = m_cols;
  ws.ws_xpixel = width();
  ws.ws_ypixel = height();
  ioctl(m_ptyMasterFd, TIOCSWINSZ, &ws);

  int flags = fcntl(m_ptyMasterFd, F_GETFL, 0);
  fcntl(m_ptyMasterFd, F_SETFL, flags | O_NONBLOCK);

  updateMouseEncoderSize();
  if (m_selectionGesture) ghostty_selection_gesture_reset(m_selectionGesture, m_terminal);
  m_selecting = false;
  clearTypedLine();
  m_cursorPhase = true;
  m_scrollOffset = 0;
  m_newOutputPending = false;
  newOutputPendingChanged();
  scrollOffsetChanged();
  scrollMaxChanged();
  m_exitCode = -1;
  exitCodeChanged();
  setProcessRunning(true);
  installTerminalCallbacks();
  refreshTitle(); // clear any title left over from the previous shell
  m_forceFullRedraw = true;
  updateCursorTimer();

  m_running = true;
  m_readerThread = std::thread(&TerminalItem::ptyReaderLoop, this);
}

void TerminalItem::stop() {
  clearTypedLine();
  m_cursorTimer.stop();
  m_bellTimer.stop();
  m_searchFeedTimer.stop();
  m_bellFlash = false;
  // The reader thread clears m_running when the shell exits on its own, but
  // the thread is still joinable and the child may still need reaping. Never
  // return early here: a joinable std::thread destructor calls terminate().
  if (!m_running && m_ptyMasterFd < 0 && m_ptyPid <= 0 && !m_readerThread.joinable())
    return;
  m_running = false;

  // Wake up / stop the reader thread: close the master fd so the shell on the
  // slave side gets hung up (SIGHUP / EIO) and the blocked poll/read returns.
  int fd;
  {
    std::lock_guard<std::mutex> lock(m_ptyMutex);
    fd = m_ptyMasterFd;
    m_ptyMasterFd = -1;
  }
  if (fd >= 0) close(fd);

  if (m_readerThread.joinable()) m_readerThread.join();

  // Reap the shell process, capturing its exit status.
  bool reaped = false;
  int status = -1;
  {
    std::lock_guard<std::mutex> lock(m_ptyMutex);
    if (m_ptyPid > 0) {
      kill(m_ptyPid, SIGTERM);
      // Give the shell a short window to exit on its own.
      int waited = 0;
      while (waitpid(m_ptyPid, &status, WNOHANG) == 0 && waited < 100) {
        usleep(10000); // 10 ms
        waited++;
      }
      if (waitpid(m_ptyPid, &status, WNOHANG) == 0) {
        // Still alive -> terminate forcefully, then block until reaped.
        kill(m_ptyPid, SIGKILL);
        waitpid(m_ptyPid, &status, 0);
      }
      m_ptyPid = -1;
      reaped = true;
    }
  }

  if (reaped) {
    if (WIFEXITED(status))
      m_exitCode = WEXITSTATUS(status);
    else if (WIFSIGNALED(status))
      m_exitCode = -WTERMSIG(status); // negative = killed by signal
    else
      m_exitCode = -1;
    exitCodeChanged();
  }

  m_ptyMasterFd = -1;

  if (m_terminal) {
    ghostty_terminal_free(m_terminal);
    m_terminal = nullptr;
  }
  if (m_renderState) {
    ghostty_render_state_free(m_renderState);
    m_renderState = nullptr;
  }
  if (m_keyEncoder) {
    ghostty_key_encoder_free(m_keyEncoder);
    m_keyEncoder = nullptr;
  }
  if (m_mouseEncoder) {
    ghostty_mouse_encoder_free(m_mouseEncoder);
    m_mouseEncoder = nullptr;
  }

  if (!m_title.isEmpty()) {
    m_title.clear();
    titleChanged();
  }
  setProcessRunning(false);
}

void TerminalItem::ptyReaderLoop() {
  char buf[4096];

  // Both EOF and POLLHUP mean the shell is gone: reap it, record its status
  // and clear the running flag on the GUI thread.
  const auto shellExited = [this]() {
    int status = -1;
    {
      std::lock_guard<std::mutex> lock(m_ptyMutex);
      if (m_ptyPid > 0) {
        int waited = 0;
        while (waitpid(m_ptyPid, &status, WNOHANG) == 0 && waited < 100) {
          usleep(10000); // 10 ms
          waited++;
        }
        if (waitpid(m_ptyPid, &status, WNOHANG) != 0) {
          m_ptyPid = -1;
          if (WIFEXITED(status))
            m_exitCode = WEXITSTATUS(status);
          else if (WIFSIGNALED(status))
            m_exitCode = -WTERMSIG(status);
          else
            m_exitCode = -1;
          exitCodeChanged();
        }
        // If still alive, stop() will finish the teardown.
      }
    }
    QMetaObject::invokeMethod(this, [this]() { setProcessRunning(false); },
                              Qt::QueuedConnection);
  };

  while (m_running) {
    int fd;
    {
      std::lock_guard<std::mutex> lock(m_ptyMutex);
      fd = m_ptyMasterFd;
    }
    if (fd < 0) break;

    // Block until data is available instead of busy-polling with usleep().
    // A 100 ms timeout bounds how quickly m_running / fd changes are observed.
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int pr = poll(&pfd, 1, 100);
    if (pr < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (pr == 0) continue; // timeout: loop and re-check m_running / fd
    if (!(pfd.revents & POLLIN)) {
      if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) shellExited();
      break;
    }

    ssize_t n = read(fd, buf, sizeof(buf));
    if (n > 0) {
      {
        std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
        ghostty_terminal_vt_write(m_terminal, (const uint8_t *)buf, (size_t)n);
      }
      // New output while scrolled up means there's unread history.
      markNewOutput();
      // The GUI paint thread owns render-state updates, row iteration and the
      // search object; coalesce bursts of PTY output into one queued repaint
      // and re-drive any active search from there.
      if (!m_updatePending.exchange(true)) {
        QMetaObject::invokeMethod(this, [this]() {
          m_updatePending = false;
          update();
          refreshTitle(); // safety net if the terminal callback races with output
          if (!m_suspended) m_searchFeedTimer.start();
        }, Qt::QueuedConnection);
      }
    } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
      shellExited();
      break;
    }
  }
  m_running = false;
}

void TerminalItem::ptyWrite(const char *data, size_t len) {
  if (!m_running) return;
  std::lock_guard<std::mutex> lock(m_ptyMutex);
  if (m_ptyMasterFd < 0) return;
  ssize_t written = write(m_ptyMasterFd, data, len);
  if (written < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
    qWarning("primo.widgets terminal: PTY write failed: %s", strerror(errno));
  }
}

void TerminalItem::resizeTerminal(int cols, int rows) {
  if (cols <= 0 || rows <= 0) return;
  if (cols == m_cols && rows == m_rows) return;
  m_cols = cols;
  m_rows = rows;

  if (m_terminal) {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    ghostty_terminal_resize(m_terminal, m_cols, m_rows, 0, 0);
    ghostty_render_state_update(m_renderState, m_terminal);
  }

  if (m_ptyMasterFd >= 0) {
    struct winsize ws;
    ws.ws_row = m_rows;
    ws.ws_col = m_cols;
    ws.ws_xpixel = width();
    ws.ws_ypixel = height();
    ioctl(m_ptyMasterFd, TIOCSWINSZ, &ws);
  }

  geometryChangedSignal();
}

void TerminalItem::updateCellGeometry() {
  m_font = terminalFont();
  // Rebuild the four style variants once per geometry/font change instead of
  // allocating a QFont for every cell during paint.
  for (int i = 0; i < 4; ++i) {
    QFont f = m_font;
    f.setBold((i & 1) != 0);
    f.setItalic((i & 2) != 0);
    m_styleFonts[i] = f;
  }
  QFontMetricsF fm(m_font);
  // Keep the grid on whole pixels. Fractional cell sizes put every row's text
  // at a different subpixel offset and leave antialiased seams between the
  // row background fills, which makes output look uneven and blurry.
  m_cellWidth = qMax(4.0, std::ceil(fm.horizontalAdvance(QLatin1Char('M'))));
  const qreal glyphBox = fm.ascent() + fm.descent();
  m_cellHeight = qMax(8.0, qMax(glyphBox + 1.0, std::ceil(fm.lineSpacing() * m_lineHeight)));
  // Place a single text line at this offset from the row's top. Computing it
  // here keeps the baseline integral and independent of QPainter's alignment
  // math inside a stretched cell.
  m_textBaselineOffset = std::floor((m_cellHeight - glyphBox) / 2.0 + fm.ascent());
  m_textAscent = fm.ascent();

  if (m_enabled && width() > 0 && height() > 0) {
    const qreal availW = qMax(1.0, width() - 2.0 * m_padding);
    const qreal availH = qMax(1.0, height() - 2.0 * m_padding);
    int newCols = qMax(1, (int)(availW / m_cellWidth));
    int newRows = qMax(1, (int)(availH / m_cellHeight));
    resizeTerminal(newCols, newRows);
  }
  updateMouseEncoderSize();
}

void TerminalItem::updateMouseEncoderSize() {
  if (!m_mouseEncoder) return;
  GhosttyMouseEncoderSize size = {};
  size.screen_width = (uint32_t)qMax(0.0, width() - 2.0 * m_padding);
  size.screen_height = (uint32_t)qMax(0.0, height() - 2.0 * m_padding);
  size.cell_width = (uint32_t)qMax(0.0, m_cellWidth);
  size.cell_height = (uint32_t)qMax(0.0, m_cellHeight);
  size.padding_left = (uint32_t)m_padding;
  size.padding_top = (uint32_t)m_padding;
  ghostty_mouse_encoder_setopt(m_mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size);
}

void TerminalItem::clearError() { m_lastError.clear(); errorChanged(); }

void TerminalItem::setError(const QString &err) {
  m_lastError = err;
  errorChanged();
}

// OSC 7 often reports a file:// URL; make it a short, human-readable path.
static QString shortenedPwd(const QString &raw) {
  QString path = raw;
  if (path.startsWith(QLatin1String("file://"))) {
    const QUrl url(path);
    if (url.isLocalFile()) path = url.toLocalFile();
  }
  while (path.length() > 1 && path.endsWith(QLatin1Char('/'))) path.chop(1);

  const QString home = QDir::homePath();
  if (!home.isEmpty()) {
    if (path == home) return QStringLiteral("~");
    if (path.startsWith(home + QLatin1Char('/')))
      path = QStringLiteral("~") + path.mid(home.length());
  }
  if (path.length() > 28) {
    const QStringList parts = path.split(QLatin1Char('/'), Qt::SkipEmptyParts);
    if (parts.size() >= 2)
      return QStringLiteral("…/") + parts.at(parts.size() - 2) + QLatin1Char('/') + parts.last();
    return QStringLiteral("…") + path.right(27);
  }
  return path;
}

void TerminalItem::refreshTitle() {
  if (!m_terminal) return;
  QString candidate;
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    GhosttyString value = {};
    if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_TITLE, &value) == GHOSTTY_SUCCESS
        && value.len > 0 && value.ptr) {
      candidate = QString::fromUtf8(reinterpret_cast<const char *>(value.ptr), (int)value.len);
    }
    if (candidate.isEmpty()) {
      GhosttyString pwd = {};
      if (ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_PWD, &pwd) == GHOSTTY_SUCCESS
          && pwd.len > 0 && pwd.ptr) {
        const QString raw = QString::fromUtf8(reinterpret_cast<const char *>(pwd.ptr), (int)pwd.len);
        candidate = shortenedPwd(raw);
      }
    }
  }
  if (candidate != m_title) {
    m_title = candidate;
    titleChanged();
  }
}

void TerminalItem::setProcessRunning(bool running) {
  if (m_processRunning == running) return;
  m_processRunning = running;
  processRunningChanged();
  update();
}

void TerminalItem::clearScreenLocal() {
  if (!m_terminal || !m_renderState) return;
  scrollToBottom();
  // Write the clear sequence into the emulator, not into the PTY: the shell
  // or full-screen app should never see these bytes as input.
  const char clearSeq[] = "\033[H\033[2J";
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    ghostty_terminal_vt_write(m_terminal, (const uint8_t *)clearSeq, sizeof(clearSeq) - 1);
    ghostty_render_state_update(m_renderState, m_terminal);
  }
  m_forceFullRedraw = true;
  update();
}

static QColor ghosttyColorToQColor(const GhosttyColorRgb &color) {
  return QColor(color.r, color.g, color.b);
}

static QColor ghosttyStyleColorToQColor(const GhosttyStyleColor &color,
                                        const GhosttyColorRgb palette[256],
                                        const QColor &fallback) {
  if (color.tag == GHOSTTY_STYLE_COLOR_RGB)
    return QColor(color.value.rgb.r, color.value.rgb.g, color.value.rgb.b);
  if (color.tag == GHOSTTY_STYLE_COLOR_PALETTE && color.value.palette < 256)
    return ghosttyColorToQColor(palette[color.value.palette]);
  return fallback;
}

static void drawDecoration(QPainter *p, const QRectF &r, qreal baseline,
                           const QColor &color, int kind) {
  // GhosttySgrUnderline values. Decorations follow the text baseline rather
  // than the cell box so they stay attached when lineHeight stretches rows.
  if (kind == 0 /* none */) return;
  p->setPen(color);
  const qreal left = r.left();
  const qreal right = r.right();
  const qreal y = baseline + 2.0;
  switch (kind) {
    case 2: // double
      p->drawLine(left, y - 1.0, right, y - 1.0);
      p->drawLine(left, y + 2.0, right, y + 2.0);
      break;
    case 3: { // curly: small zig-zag below the baseline
      const qreal step = qMax(2.0, r.width() / 6.0);
      QPointF prev(left, y);
      bool up = true;
      for (qreal x = left + step; x <= right + 0.1; x += step) {
        const QPointF next(x, up ? y - 1.0 : y + 2.0);
        p->drawLine(prev, next);
        prev = next;
        up = !up;
      }
      break;
    }
    case 4: // dotted
      for (qreal x = left; x < right; x += 4.0)
        p->drawLine(QPointF(x, y), QPointF(qMin(x + 1.0, right), y));
      break;
    case 5: // dashed
      for (qreal x = left; x < right; x += 7.0)
        p->drawLine(QPointF(x, y), QPointF(qMin(x + 4.0, right), y));
      break;
    default: // single
      p->drawLine(left, y, right, y);
      break;
  }
}

void TerminalItem::paint(QPainter *painter) {
  const QRectF rect = boundingRect();
  if (!m_enabled || !m_terminal || !m_renderState) {
    painter->fillRect(rect, m_background);
    if (!m_lastError.isEmpty()) {
      painter->setPen(m_foreground);
      painter->drawText(rect, Qt::AlignCenter, m_lastError);
    }
    return;
  }

  painter->fillRect(rect, m_background);
  // A workspace-hidden pane keeps its shell alive but does not draw.
  if (m_suspended) return;
  if (m_cols <= 0 || m_rows <= 0 || m_cellWidth <= 0 || m_cellHeight <= 0) return;

  // Only the GUI thread updates/iterates the render state, so the snapshot is
  // stable while we draw this frame.
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    ghostty_render_state_update(m_renderState, m_terminal);
  }

  const QSize size = rect.size().toSize();
  bool fullRedraw = (m_frame.size() != size) || m_forceFullRedraw;
  m_forceFullRedraw = false;
  if (fullRedraw) {
    m_frame = QImage(size, QImage::Format_ARGB32_Premultiplied);
    m_frame.fill(m_background);
  }

  GhosttyRenderStateDirty dirty = GHOSTTY_RENDER_STATE_DIRTY_FULL;
  ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty);
  const bool redrawAll = fullRedraw || dirty != GHOSTTY_RENDER_STATE_DIRTY_PARTIAL;

  GhosttyColorRgb palette[256] = {};
  ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_COLOR_PALETTE, &palette);

  GhosttyRenderStateRowIterator iter = nullptr;
  GhosttyResult r = ghostty_render_state_row_iterator_new(nullptr, &iter);
  if (r != GHOSTTY_SUCCESS || !iter) return;
  r = ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iter);
  if (r != GHOSTTY_SUCCESS) {
    ghostty_render_state_row_iterator_free(iter);
    return;
  }

  GhosttyRenderStateRowCells cells = nullptr;
  ghostty_render_state_row_cells_new(nullptr, &cells);

  QPainter fp(&m_frame);
  fp.setFont(terminalFont());
  fp.setRenderHint(QPainter::TextAntialiasing, true);

  uint16_t dirtyRow = 0;
  while (redrawAll ? ghostty_render_state_row_iterator_next(iter)
                   : ghostty_render_state_row_iterator_next_dirty(iter, &dirtyRow)) {
    int rowY = 0;
    ghostty_render_state_row_get(iter, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &rowY);
    ghostty_render_state_row_get(iter, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells);

    const qreal y = m_padding + rowY * m_cellHeight;
    int col = 0;

    // Clear the entire row area before drawing cells. This ensures that
    // rows that became empty (e.g. after `clear`) or rows where the column
    // count decreased (e.g. after split panes) don't retain stale content.
    fp.fillRect(m_padding, y, m_cols * m_cellWidth, m_cellHeight, m_background);

    ghostty_render_state_row_cells_next(cells);
    do {
      GhosttyCell raw = 0;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw);
      bool hasLink = false;
      ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_HYPERLINK, &hasLink);
      GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
      ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
      const int span = (wide == GHOSTTY_CELL_WIDE_WIDE) ? 2 : 1;

      const qreal x = m_padding + col * m_cellWidth;
      const QRectF cellRect(x, y, span * m_cellWidth, m_cellHeight);
      // The row was cleared once above; filling every cell here again is
      // redundant and can paint over the descenders of the row above when the
      // cell box is tight.

      if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD) {
        col += span;
        if (!ghostty_render_state_row_cells_next(cells)) break;
        continue;
      }

      // Grow the grapheme buffer only when a cluster is longer than the
      // stack buffer, so long emoji/ZWJ sequences are never truncated.
      uint8_t smallBuf[64];
      GhosttyBuffer buf = {smallBuf, sizeof(smallBuf), 0};
      GhosttyResult gr = ghostty_render_state_row_cells_get(
          cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buf);
      QByteArray owned;
      if (gr == GHOSTTY_OUT_OF_SPACE && buf.len > 0) {
        owned.resize((int)buf.len);
        buf.ptr = (uint8_t *)owned.data();
        buf.cap = (size_t)owned.size();
        gr = ghostty_render_state_row_cells_get(
            cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buf);
      }
      if (gr != GHOSTTY_SUCCESS || buf.len == 0) {
        col += span;
        if (!ghostty_render_state_row_cells_next(cells)) break;
        continue;
      }
      const QString text = QString::fromUtf8((const char *)buf.ptr, (int)buf.len);

      GhosttyStyle style;
      ghostty_style_default(&style);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style);

      GhosttyColorRgb fg = {0, 0, 0};
      GhosttyColorRgb bg = {0, 0, 0};
      const bool hasFg = ghostty_render_state_row_cells_get(
          cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg) == GHOSTTY_SUCCESS;
      const bool hasBg = ghostty_render_state_row_cells_get(
          cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg) == GHOSTTY_SUCCESS;

      QColor cellBg = hasBg ? ghosttyColorToQColor(bg) : m_background;
      QColor cellFg = hasFg ? ghosttyColorToQColor(fg) : m_foreground;

      bool selected = false;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED,
                                         &selected);
      if (style.inverse) qSwap(cellFg, cellBg);
      if (selected) qSwap(cellFg, cellBg);
      if (style.faint) cellFg.setAlphaF(cellFg.alphaF() * 0.55);

      if (hasBg || selected || style.inverse || style.bold) fp.fillRect(cellRect, cellBg);

      fp.setFont(m_styleFonts[(style.bold ? 1 : 0) | (style.italic ? 2 : 0)]);

      if (!style.invisible) {
        fp.setPen(cellFg);
        // Draw at the precomputed baseline. AlignVCenter would recompute the
        // baseline from the font's own box for each stretched cell, so glyphs
        // drift relative to the grid when lineHeight != 1.
        qreal textX = x;
        if (span > 1) {
          const qreal textWidth = QFontMetricsF(fp.font()).horizontalAdvance(text);
          // Never let an oversized cluster spill back into the previous cell.
          textX = qMax(x, x + (span * m_cellWidth - textWidth) / 2.0);
        }
        fp.drawText(QPointF(textX, y + m_textBaselineOffset), text);
      }

      const qreal textBaseline = y + m_textBaselineOffset;
      const QColor underlineColor =
          ghosttyStyleColorToQColor(style.underline_color, palette, cellFg);
      drawDecoration(&fp, cellRect, textBaseline, underlineColor, style.underline);
      if (style.strikethrough) {
        fp.setPen(cellFg);
        const qreal strikeY = textBaseline - m_textAscent * 0.35;
        fp.drawLine(cellRect.left(), strikeY, cellRect.right(), strikeY);
      }
      if (style.overline) {
        fp.setPen(cellFg);
        const qreal overY = textBaseline - m_textAscent + 1.0;
        fp.drawLine(cellRect.left(), overY, cellRect.right(), overY);
      }

      // Cells carrying an OSC 8 hyperlink get a thin underline so they are
      // recognizable as clickable (opened with Ctrl+click).
      if (hasLink) {
        fp.setPen(cellFg);
        fp.drawLine(cellRect.left(), textBaseline + 2.0,
                    cellRect.right(), textBaseline + 2.0);
      }

      col += span;
    } while (ghostty_render_state_row_cells_next(cells));
  }
  fp.end();

  ghostty_render_state_row_cells_free(cells);
  ghostty_render_state_row_iterator_free(iter);

  painter->drawImage(0, 0, m_frame);

  // Search match highlights: draw a dim rect over each viewport match, and a
  // brighter outline around the currently selected match.
  if (m_search && !m_searchNeedle.isEmpty()) {
    GhosttySelectionBuffer buf = {};
    buf.ptr = nullptr;
    buf.cap = 0;
    if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &buf) == GHOSTTY_OUT_OF_SPACE && buf.len > 0) {
      QVector<GhosttySelection> matches(buf.len);
      buf.ptr = matches.data();
      buf.cap = buf.len;
      buf.len = 0;
      if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &buf) == GHOSTTY_SUCCESS) {
        QColor hl = m_foreground;
        hl.setAlphaF(0.3);
        painter->setPen(Qt::NoPen);
        painter->setBrush(hl);
        for (size_t i = 0; i < buf.len; ++i) {
          const GhosttySelection &sel = buf.ptr[i];
          int x0 = qMin(sel.start.x, sel.end.x);
          int x1 = qMax(sel.start.x, sel.end.x);
          int y0 = qMin(sel.start.y, sel.end.y);
          int y1 = qMax(sel.start.y, sel.end.y);
          QRectF highlight(
              m_padding + x0 * m_cellWidth,
              m_padding + y0 * m_cellHeight,
              (x1 - x0 + 1) * m_cellWidth,
              y1 > y0 ? (y1 - y0 + 1) * m_cellHeight : m_cellHeight);
          painter->drawRoundedRect(highlight, 2, 2);
        }
      }
    }
    // Selected match: brighter outline.
    GhosttySelection sel = {};
    if (ghostty_search_get(m_search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &sel) == GHOSTTY_SUCCESS) {
      int x0 = qMin(sel.start.x, sel.end.x);
      int x1 = qMax(sel.start.x, sel.end.x);
      int y0 = qMin(sel.start.y, sel.end.y);
      int y1 = qMax(sel.start.y, sel.end.y);
      QRectF selRect(
          m_padding + x0 * m_cellWidth,
          m_padding + y0 * m_cellHeight,
          (x1 - x0 + 1) * m_cellWidth,
          y1 > y0 ? (y1 - y0 + 1) * m_cellHeight : m_cellHeight);
      painter->setPen(m_foreground);
      painter->setBrush(Qt::NoBrush);
      painter->drawRoundedRect(selRect, 2, 2);
    }
  }

  if (m_bellFlash) {
    painter->setPen(Qt::NoPen);
    painter->fillRect(rect, QColor(255, 255, 255, 60));
  }

  // Cursor -----------------------------------------------------------------
  bool cursorVisible = false;
  ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISIBLE,
                           &cursorVisible);
  bool cursorHasPosition = false;
  ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_HAS_VALUE,
                           &cursorHasPosition);
  if (cursorVisible && cursorHasPosition && m_processRunning) {
    bool blink = false;
    ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_BLINKING, &blink);
    // An unfocused pane still shows a steady cursor; blinking is focus-only.
    if (!(m_cursorBlink && m_focused && blink && !m_cursorPhase)) {
      uint16_t cx = 0, cy = 0;
      ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_X, &cx);
      ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_Y, &cy);
      int ghostStyle = 0;
      ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE,
                               &ghostStyle);

      const QRectF cell(m_padding + cx * m_cellWidth,
                        m_padding + cy * m_cellHeight,
                        m_cellWidth, m_cellHeight);
      bool hasCursorColor = false;
      GhosttyColorRgb cursorRgb = {0, 0, 0};
      ghostty_render_state_get(m_renderState,
                               GHOSTTY_RENDER_STATE_DATA_COLOR_CURSOR_HAS_VALUE,
                               &hasCursorColor);
      if (hasCursorColor)
        ghostty_render_state_get(m_renderState, GHOSTTY_RENDER_STATE_DATA_COLOR_CURSOR,
                                 &cursorRgb);
      QColor cursorColor = hasCursorColor ? ghosttyColorToQColor(cursorRgb) : m_foreground;

      int style = m_cursorStyle >= 0 ? m_cursorStyle : ghostStyle;
      switch (style) {
        case 2: // underline - follow the text baseline, not the stretched cell
          cursorColor.setAlphaF(0.9);
          painter->fillRect(
              QRectF(cell.left(), cell.top() + m_textBaselineOffset + 2.0,
                     cell.width(), 2.0), cursorColor);
          break;
        case 0: // bar
          painter->fillRect(QRectF(cell.left(), cell.top(), qMax(2.0, m_cellWidth / 8.0),
                                   cell.height()), cursorColor);
          break;
        case 3: // hollow block
          painter->setPen(cursorColor);
          painter->drawRect(cell.adjusted(1, 1, -1, -1));
          break;
        default: { // block
          QColor fill = cursorColor;
          fill.setAlphaF(0.65);
          painter->fillRect(cell, fill);
          break;
        }
      }
    }
  }

  ghostty_render_state_clean(m_renderState);
}
void TerminalItem::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) {
  QQuickPaintedItem::geometryChange(newGeometry, oldGeometry);
  updateCellGeometry();
  update();
  geometryChangedSignal();
}

bool TerminalItem::event(QEvent *event) {
  if (event->type() == QEvent::FocusIn) {
    m_focused = true;
    clearTypedLine();
    focusedChanged();
    updateCursorTimer();
    encodeFocus(true);
    return true;
  } else if (event->type() == QEvent::FocusOut) {
    m_focused = false;
    clearTypedLine();
    focusedChanged();
    updateCursorTimer();
    encodeFocus(false);
    return true;
  }
  return QQuickPaintedItem::event(event);
}

void TerminalItem::encodeFocus(bool gained) {
  if (!m_running) return;
  char buf[16];
  size_t written = 0;
  GhosttyFocusEvent event = gained ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST;
  GhosttyResult r = ghostty_focus_encode(event, buf, sizeof(buf), &written);
  if (r == GHOSTTY_SUCCESS && written > 0) {
    ptyWrite(buf, written);
  }
}

// Modifier bits passed between QML/C++: shift=1, ctrl=2, alt=4, meta=8.
static int qtModsToBits(Qt::KeyboardModifiers mods) {
  int bits = 0;
  if (mods & Qt::ShiftModifier) bits |= 1;
  if (mods & Qt::ControlModifier) bits |= 2;
  if (mods & Qt::AltModifier) bits |= 4;
  if (mods & Qt::MetaModifier) bits |= 8;
  return bits;
}

// libghostty-vt's key encoder needs the UTF-8 text of printable keys; without
// it, encoding a plain letter returns success but writes zero bytes.
static QString printableKeyText(int key, const QString &text) {
  if (!text.isEmpty()) return text;
  if (key >= Qt::Key_A && key <= Qt::Key_Z) return QString(QChar(key + ('a' - 'A')));
  if (key >= Qt::Key_0 && key <= Qt::Key_9) return QString(QChar(key));
  if (key == Qt::Key_Space) return QStringLiteral(" ");
  return QString();
}

void TerminalItem::keyPressEvent(QKeyEvent *event) {
  if (m_suspended) return;
  const int mods = qtModsToBits(event->modifiers());
  const bool ctrl = (mods & 2) != 0;
  const bool shift = (mods & 1) != 0;
  const int key = event->key();

  // Terminal-style clipboard shortcuts, handled before VT encoding.
  if (ctrl && shift) {
    if (key == Qt::Key_V) {
      if (QClipboard *clipboard = QGuiApplication::clipboard())
        pasteText(clipboard->text(QClipboard::Clipboard));
      event->accept();
      return;
    }
    if (key == Qt::Key_C) {
      copySelection();
      event->accept();
      return;
    }
    if (key == Qt::Key_N) {
      Q_EMIT newTabRequested();
      event->accept();
      return;
    }
    if (key == Qt::Key_D || key == Qt::Key_E) {
      Q_EMIT splitRequested(key == Qt::Key_D ? QStringLiteral("horizontal")
                                             : QStringLiteral("vertical"));
      event->accept();
      return;
    }
    if (key == Qt::Key_W) {
      Q_EMIT closePaneRequested();
      event->accept();
      return;
    }
  }

  // Scrollback: Shift+PageUp/PageDown move the viewport without touching the PTY.
  if (shift && m_rows > 0) {
    if (key == Qt::Key_PageUp) {
      scrollViewport(-m_rows);
      event->accept();
      return;
    }
    if (key == Qt::Key_PageDown) {
      scrollViewport(m_rows);
      event->accept();
      return;
    }
  }

  // Ctrl+F opens the find bar instead of being sent to the PTY.
  if (ctrl && key == Qt::Key_F) {
    Q_EMIT findRequested();
    event->accept();
    return;
  }

  // Ctrl+L clears the emulator's screen locally; sending the sequence to the
  // PTY would inject it as input into whatever program is running.
  if (ctrl && key == Qt::Key_L) {
    clearScreenLocal();
    event->accept();
    return;
  }

  encodeKey(key, printableKeyText(key, event->text()), mods, true);
}

void TerminalItem::keyReleaseEvent(QKeyEvent *event) {
  if (m_suspended) return;
  encodeKey(event->key(), printableKeyText(event->key(), event->text()),
            qtModsToBits(event->modifiers()), false);
}

void TerminalItem::encodeKey(int key, const QString &text, int mods, bool pressed) {
  if (!m_terminal || !m_keyEncoder || !m_running || m_suspended) return;

  // Any keypress returns the viewport to the bottom (leaves scrollback) and
  // clears any active text selection.
  if (pressed) {
    if (m_scrollOffset > 0) scrollToBottom();
    if (m_selecting) {
      m_selecting = false;
      ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nullptr);
      selectionChanged();
      update();
    }

    trackTypedLine(key, text, mods);
    if (m_exitClearsScreen && (key == Qt::Key_Return || key == Qt::Key_Enter)) {
      const bool isExit = (mods == 0 && m_typedLine.trimmed() == QLatin1String("exit"));
      clearTypedLine();
      // Full-screen apps (vim, less, ...) own Enter; never hijack it there.
      if (isExit && !terminalInAlternateScreen()) {
        // The shell's line editor already holds "exit" — erase it before
        // clearing so a later Enter cannot exit the shell.
        const char killLine[] = "\x15"; // Ctrl+U / unix-line-discard
        ptyWrite(killLine, 1);
        clearScreenLocal();
        return;
      }
    }
  }

  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    ghostty_key_encoder_setopt_from_terminal(m_keyEncoder, m_terminal);
  }

  GhosttyKeyEvent event = nullptr;
  ghostty_key_event_new(nullptr, &event);

  ghostty_key_event_set_action(event, pressed ? GHOSTTY_KEY_ACTION_PRESS : GHOSTTY_KEY_ACTION_RELEASE);

  // Only printable text belongs here; control characters and function keys
  // must be left unset so the encoder uses the logical key instead.
  const QByteArray utf8 = text.toUtf8();
  if (!utf8.isEmpty() && utf8.length() == 1 &&
      (uchar)utf8.at(0) >= 0x20 && (uchar)utf8.at(0) != 0x7f) {
    ghostty_key_event_set_utf8(event, utf8.constData(), (size_t)utf8.length());
  }

  GhosttyKey gk = GHOSTTY_KEY_UNIDENTIFIED;
  switch (key) {
    case Qt::Key_Escape: gk = GHOSTTY_KEY_ESCAPE; break;
    case Qt::Key_Tab: gk = GHOSTTY_KEY_TAB; break;
    case Qt::Key_Backtab: gk = GHOSTTY_KEY_TAB; break;
    case Qt::Key_Backspace: gk = GHOSTTY_KEY_BACKSPACE; break;
    case Qt::Key_Return: case Qt::Key_Enter: gk = GHOSTTY_KEY_ENTER; break;
    case Qt::Key_Insert: gk = GHOSTTY_KEY_INSERT; break;
    case Qt::Key_Delete: gk = GHOSTTY_KEY_DELETE; break;
    case Qt::Key_Pause: gk = GHOSTTY_KEY_PAUSE; break;
    case Qt::Key_Print: gk = GHOSTTY_KEY_PRINT_SCREEN; break;
    case Qt::Key_Home: gk = GHOSTTY_KEY_HOME; break;
    case Qt::Key_End: gk = GHOSTTY_KEY_END; break;
    case Qt::Key_Left: gk = GHOSTTY_KEY_ARROW_LEFT; break;
    case Qt::Key_Up: gk = GHOSTTY_KEY_ARROW_UP; break;
    case Qt::Key_Right: gk = GHOSTTY_KEY_ARROW_RIGHT; break;
    case Qt::Key_Down: gk = GHOSTTY_KEY_ARROW_DOWN; break;
    case Qt::Key_PageUp: gk = GHOSTTY_KEY_PAGE_UP; break;
    case Qt::Key_PageDown: gk = GHOSTTY_KEY_PAGE_DOWN; break;
    case Qt::Key_F1: gk = GHOSTTY_KEY_F1; break;
    case Qt::Key_F2: gk = GHOSTTY_KEY_F2; break;
    case Qt::Key_F3: gk = GHOSTTY_KEY_F3; break;
    case Qt::Key_F4: gk = GHOSTTY_KEY_F4; break;
    case Qt::Key_F5: gk = GHOSTTY_KEY_F5; break;
    case Qt::Key_F6: gk = GHOSTTY_KEY_F6; break;
    case Qt::Key_F7: gk = GHOSTTY_KEY_F7; break;
    case Qt::Key_F8: gk = GHOSTTY_KEY_F8; break;
    case Qt::Key_F9: gk = GHOSTTY_KEY_F9; break;
    case Qt::Key_F10: gk = GHOSTTY_KEY_F10; break;
    case Qt::Key_F11: gk = GHOSTTY_KEY_F11; break;
    case Qt::Key_F12: gk = GHOSTTY_KEY_F12; break;
    case Qt::Key_Space: gk = GHOSTTY_KEY_SPACE; break;
    default: {
      if (key >= Qt::Key_A && key <= Qt::Key_Z) {
        gk = (GhosttyKey)(GHOSTTY_KEY_A + (key - Qt::Key_A));
      } else if (key >= Qt::Key_0 && key <= Qt::Key_9) {
        gk = (GhosttyKey)(GHOSTTY_KEY_DIGIT_0 + (key - Qt::Key_0));
      }
    }
  }
  ghostty_key_event_set_key(event, gk);

  GhosttyMods gmods = 0;
  if (mods & 1) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_SHIFT);
  if (mods & 2) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_CTRL);
  if (mods & 4) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_ALT);
  if (mods & 8) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_SUPER);
  ghostty_key_event_set_mods(event, gmods);

  char buf[256];
  size_t written = 0;
  GhosttyResult r = ghostty_key_encoder_encode(m_keyEncoder, event, buf, sizeof(buf), &written);
  if (r == GHOSTTY_SUCCESS && written > 0) {
    ptyWrite(buf, written);
  }

  ghostty_key_event_free(event);
}

bool TerminalItem::cellAt(qreal x, qreal y, uint16_t *col, uint32_t *row) const {
  const qreal cx = x - m_padding;
  const qreal cy = y - m_padding;
  if (cx < 0 || cy < 0 || m_cellWidth <= 0 || m_cellHeight <= 0) return false;
  const int c = (int)(cx / m_cellWidth);
  const int r = (int)(cy / m_cellHeight);
  if (c < 0 || c >= m_cols || r < 0 || r >= m_rows) return false;
  *col = (uint16_t)c;
  *row = (uint32_t)r;
  return true;
}

static GhosttyPoint viewportPoint(uint16_t col, uint32_t row) {
  GhosttyPoint point = {};
  point.tag = GHOSTTY_POINT_TAG_VIEWPORT;
  point.value.coordinate.x = col;
  point.value.coordinate.y = row;
  return point;
}

bool TerminalItem::linkUriAt(qreal x, qreal y, QString *uri) const {
  if (!m_terminal || !uri) return false;
  uint16_t col = 0;
  uint32_t row = 0;
  if (!cellAt(x, y, &col, &row)) return false;

  std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
  const GhosttyPoint point = viewportPoint(col, row);
  GhosttyGridRef ref = {};
  if (ghostty_terminal_grid_ref(m_terminal, point, &ref) != GHOSTTY_SUCCESS)
    return false;

  uint8_t buf[512];
  size_t len = sizeof(buf);
  GhosttyResult r = ghostty_grid_ref_hyperlink_uri(&ref, buf, sizeof(buf), &len);
  if (r == GHOSTTY_OUT_OF_SPACE && len > 0 && len <= sizeof(buf)) {
    r = ghostty_grid_ref_hyperlink_uri(&ref, buf, sizeof(buf), &len);
  }
  if (r != GHOSTTY_SUCCESS || len == 0) return false;
  *uri = QString::fromUtf8((const char *)buf, (int)len);
  return !uri->isEmpty();
}

static bool terminalHasMouseTracking(GhosttyTerminal terminal) {
  if (!terminal) return false;
  GhosttyMouseTrackingMode tracking = GHOSTTY_MOUSE_TRACKING_NONE;
  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
  return tracking != GHOSTTY_MOUSE_TRACKING_NONE;
}

void TerminalItem::beginSelection(qreal x, qreal y, int clickCount) {
  if (!m_terminal || terminalHasMouseTracking(m_terminal)) return;
  uint16_t col = 0;
  uint32_t row = 0;
  if (!cellAt(x, y, &col, &row)) return;

  m_anchorCol = col;
  m_anchorRow = row;
  m_clickCount = clickCount;
  m_selecting = true;

  const GhosttyPoint point = viewportPoint(col, row);
  GhosttyGridRef ref = {};
  if (ghostty_terminal_grid_ref(m_terminal, point, &ref) != GHOSTTY_SUCCESS) return;
  m_anchorRef = ref;

  GhosttySelection selection = {};
  if (clickCount >= 3) {
    GhosttyTerminalSelectLineOptions options = GHOSTTY_INIT_SIZED(GhosttyTerminalSelectLineOptions);
    options.ref = ref;
    if (ghostty_terminal_select_line(m_terminal, &options, &selection) != GHOSTTY_SUCCESS) return;
  } else if (clickCount == 2) {
    GhosttyTerminalSelectWordOptions options = GHOSTTY_INIT_SIZED(GhosttyTerminalSelectWordOptions);
    options.ref = ref;
    if (ghostty_terminal_select_word(m_terminal, &options, &selection) != GHOSTTY_SUCCESS) return;
  } else {
    selection.start = ref;
    selection.end = ref;
  }
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
  update();
}

void TerminalItem::dragSelection(qreal x, qreal y) {
  if (!m_terminal || !m_selecting) return;
  uint16_t col = 0;
  uint32_t row = 0;
  if (!cellAt(x, y, &col, &row)) return;

  const GhosttyPoint point = viewportPoint(col, row);
  GhosttyGridRef ref = {};
  if (ghostty_terminal_grid_ref(m_terminal, point, &ref) != GHOSTTY_SUCCESS) return;

  GhosttySelection selection = {};
  if (m_clickCount >= 3) {
    GhosttyTerminalSelectLineOptions options = GHOSTTY_INIT_SIZED(GhosttyTerminalSelectLineOptions);
    options.ref = ref;
    if (ghostty_terminal_select_line(m_terminal, &options, &selection) != GHOSTTY_SUCCESS) return;
  } else if (m_clickCount == 2) {
    GhosttyTerminalSelectWordBetweenOptions options =
        GHOSTTY_INIT_SIZED(GhosttyTerminalSelectWordBetweenOptions);
    options.start = m_anchorRef;
    options.end = ref;
    if (ghostty_terminal_select_word_between(m_terminal, &options, &selection) != GHOSTTY_SUCCESS)
      return;
  } else {
    selection.start = m_anchorRef;
    selection.end = ref;
  }
  ghostty_terminal_set(m_terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection);
  update();
}

void TerminalItem::endSelection() {
  if (!m_selecting) return;
  m_selecting = false;
  copySelection();
}

void TerminalItem::copySelection() {
  if (!m_terminal) return;
  GhosttyTerminalSelectionFormatOptions options =
      GHOSTTY_INIT_SIZED(GhosttyTerminalSelectionFormatOptions);
  options.emit = GHOSTTY_FORMATTER_FORMAT_PLAIN;
  options.unwrap = true;
  options.trim = true;

  uint8_t *data = nullptr;
  size_t len = 0;
  GhosttyResult r = ghostty_terminal_selection_format_alloc(
      m_terminal, nullptr, options, &data, &len);
  if (r != GHOSTTY_SUCCESS || !data || len == 0) {
    if (data) ghostty_free(nullptr, data, len);
    return;
  }
  const QString text = QString::fromUtf8((const char *)data, (int)len);
  ghostty_free(nullptr, data, len);
  if (QClipboard *clipboard = QGuiApplication::clipboard()) {
    clipboard->setText(text, QClipboard::Clipboard);
    clipboard->setText(text, QClipboard::Selection);
    copied(text);
  }
}

void TerminalItem::encodeMouse(int action, int button, qreal x, qreal y, int mods) {
  if (!m_terminal || !m_mouseEncoder || !m_running) return;
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    ghostty_mouse_encoder_setopt_from_terminal(m_mouseEncoder, m_terminal);
    GhosttyMouseTrackingMode tracking = GHOSTTY_MOUSE_TRACKING_NONE;
    ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
    // With tracking off, the left button is handled locally as text selection.
    if (tracking == GHOSTTY_MOUSE_TRACKING_NONE && button == GHOSTTY_MOUSE_BUTTON_LEFT)
      return;
    bool anyPressed = m_selecting;
    ghostty_mouse_encoder_setopt(m_mouseEncoder,
                                 GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &anyPressed);
  }
  updateMouseEncoderSize();

  GhosttyMouseEvent event = nullptr;
  ghostty_mouse_event_new(nullptr, &event);
  ghostty_mouse_event_set_action(event, (GhosttyMouseAction)action);
  ghostty_mouse_event_set_button(event, (GhosttyMouseButton)button);
  GhosttyMousePosition position = {(float)(x - m_padding), (float)(y - m_padding)};
  ghostty_mouse_event_set_position(event, position);
  GhosttyMods gmods = 0;
  if (mods & 1) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_SHIFT);
  if (mods & 2) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_CTRL);
  if (mods & 4) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_ALT);
  if (mods & 8) gmods = (GhosttyMods)(gmods | GHOSTTY_MODS_SUPER);
  ghostty_mouse_event_set_mods(event, gmods);

  char buf[64];
  size_t written = 0;
  ghostty_mouse_encoder_encode(m_mouseEncoder, event, buf, sizeof(buf), &written);
  if (written > 0) ptyWrite(buf, written);
  ghostty_mouse_event_free(event);
}

void TerminalItem::mousePress(qreal x, qreal y, int button, int mods) {
  if (m_suspended) return;
  setFocus(true);
  if (!m_running) return;

  const qint64 now = QDateTime::currentMSecsSinceEpoch();
  m_clickCount = (now - m_lastPressMs < 450) ? qMin(3, m_clickCount + 1) : 1;
  m_lastPressMs = now;

  if (button == Qt::MiddleButton) {
    if (QClipboard *clipboard = QGuiApplication::clipboard())
      pasteText(clipboard->text(QClipboard::Selection));
    return;
  }
  if (button == Qt::RightButton) {
    // With mouse tracking the program owns right-click; otherwise copy the
    // selection to the clipboard (and primary selection).
    if (terminalHasMouseTracking(m_terminal)) {
      encodeMouse(GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_BUTTON_RIGHT, x, y, mods);
      return;
    }
    copySelection();
    return;
  }
  if (button == Qt::LeftButton && !terminalHasMouseTracking(m_terminal))
    beginSelection(x, y, m_clickCount);
  encodeMouse(GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_BUTTON_LEFT, x, y, mods);
}

void TerminalItem::mouseRelease(qreal x, qreal y, int button, int mods) {
  if (!m_running || m_suspended) return;
  if (button == Qt::LeftButton) {
    // Ctrl+click opens a hyperlink under the cursor instead of copying.
    if (mods & 2) {
      QString uri;
      if (linkUriAt(x, y, &uri) && !uri.isEmpty())
        QDesktopServices::openUrl(QUrl(uri));
      return;
    }
    endSelection();
  } else if (button == Qt::RightButton && terminalHasMouseTracking(m_terminal)) {
    encodeMouse(GHOSTTY_MOUSE_ACTION_RELEASE, GHOSTTY_MOUSE_BUTTON_RIGHT, x, y, mods);
    return;
  }
  encodeMouse(GHOSTTY_MOUSE_ACTION_RELEASE, GHOSTTY_MOUSE_BUTTON_LEFT, x, y, mods);
}

void TerminalItem::mouseMove(qreal x, qreal y, int buttons, int mods) {
  if (!m_running || m_suspended) return;
  if (m_selecting) dragSelection(x, y);
  int button = GHOSTTY_MOUSE_BUTTON_LEFT;
  if (buttons & Qt::RightButton) button = GHOSTTY_MOUSE_BUTTON_RIGHT;
  else if (buttons & Qt::MiddleButton) button = GHOSTTY_MOUSE_BUTTON_MIDDLE;
  encodeMouse(GHOSTTY_MOUSE_ACTION_MOTION, button, x, y, mods);
}

void TerminalItem::mouseWheel(qreal x, qreal y, qreal deltaX, qreal deltaY) {
  Q_UNUSED(deltaX);
  if (!m_running || m_suspended) return;
  if (deltaY == 0) return;
  int mods = qtModsToBits(QGuiApplication::keyboardModifiers());

  // Determine whether the running app has asked for mouse tracking. When it
  // has, wheel events belong to the app; otherwise they scroll our scrollback.
  bool appHasTracking = false;
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    GhosttyMouseTrackingMode tracking = GHOSTTY_MOUSE_TRACKING_NONE;
    ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking);
    appHasTracking = tracking != GHOSTTY_MOUSE_TRACKING_NONE;
  }

  if (mods & 1) { // Shift + wheel: always scroll the scrollback viewport.
    const int lines = qMin(5, qMax(1, qAbs((int)deltaY / 120))) * 3;
    scrollViewport(deltaY < 0 ? -lines : lines);
    return;
  }
  if (!appHasTracking) {
    // Plain wheel scrolls the scrollback viewport by default (most shells and
    // apps ignore mouse buttons 4/5, so sending them does nothing useful).
    const int lines = qMin(5, qMax(1, qAbs((int)deltaY / 120))) * 3;
    scrollViewport(deltaY < 0 ? -lines : lines);
    return;
  }
  const int button = deltaY < 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE;
  const int reps = qMin(5, qMax(1, qAbs((int)deltaY / 120)));
  for (int i = 0; i < reps; ++i) {
    encodeMouse(GHOSTTY_MOUSE_ACTION_PRESS, button, x, y, 0);
    encodeMouse(GHOSTTY_MOUSE_ACTION_RELEASE, button, x, y, 0);
  }
}

void TerminalItem::pasteText(const QString &text) {
  if (!m_running || m_suspended) return;
  clearTypedLine();
  QByteArray data = text.toUtf8();
  if (data.isEmpty()) return;

  // Only wrap in bracketed-paste sequences when the running app enabled mode
  // 2004. ghostty_paste_encode also strips unsafe control bytes for us.
  bool bracketed = false;
  {
    std::lock_guard<std::recursive_mutex> lock(m_terminalMutex);
    GhosttyTerminalModeConfig cfg = {};
    cfg.mode = GHOSTTY_MODE_BRACKETED_PASTE;
    if (m_terminal &&
        ghostty_terminal_get(m_terminal, GHOSTTY_TERMINAL_DATA_MODE, &cfg) == GHOSTTY_SUCCESS)
      bracketed = cfg.value;
  }

  size_t needed = 0;
  GhosttyResult r = ghostty_paste_encode(data.data(), (size_t)data.size(), bracketed,
                                         nullptr, 0, &needed);
  if (r == GHOSTTY_OUT_OF_SPACE && needed > 0) {
    QByteArray encoded;
    encoded.resize((int)needed);
    r = ghostty_paste_encode(data.data(), (size_t)data.size(), bracketed,
                             encoded.data(), (size_t)encoded.size(), &needed);
    if (r == GHOSTTY_SUCCESS) {
      encoded.resize((int)needed);
      ptyWrite(encoded.constData(), (size_t)encoded.size());
    }
  }
}

void TerminalItem::restart() {
  if (!m_enabled) return;
  stop();
  start();
}

void TerminalItem::focusIn() {
  if (m_suspended) return;
  m_focused = true;
  clearTypedLine();
  focusedChanged();
  updateCursorTimer();
  setFocus(true);
  encodeFocus(true);
}

void TerminalItem::focusOut() {
  m_focused = false;
  clearTypedLine();
  focusedChanged();
  updateCursorTimer();
  encodeFocus(false);
}
