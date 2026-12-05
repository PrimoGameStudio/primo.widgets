#include "terminalitem.h"

#include <QPainter>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QDebug>
#include <QWindow>
#include <QKeyEvent>

#include <unistd.h>
#include <stdlib.h>
#include <pty.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <signal.h>
#include <fcntl.h>
#include <cstring>
#include <cerrno>

int pty_open(int *master_fd, int *slave_fd, pid_t *pid, const char *shell) {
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
    execl(shell, shell, (char *)NULL);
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
  , m_opacity(1.0)
  , m_enabled(false)
  , m_focused(false)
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

  connect(this, &TerminalItem::enabledChanged, this, [this]() {
    if (m_enabled) start();
    else stop();
  });
}

TerminalItem::~TerminalItem() {
  stop();
  if (m_terminal) ghostty_terminal_free(m_terminal);
  if (m_renderState) ghostty_render_state_free(m_renderState);
  if (m_keyEncoder) ghostty_key_encoder_free(m_keyEncoder);
  if (m_mouseEncoder) ghostty_mouse_encoder_free(m_mouseEncoder);
}

void TerminalItem::setShell(const QString &shell) {
  if (m_shell == shell) return;
  m_shell = shell;
  shellChanged();
}

void TerminalItem::setFontFamily(const QString &family) {
  if (m_fontFamily == family) return;
  m_fontFamily = family;
  m_font = QFont(family, m_fontSize);
  updateCellGeometry();
  themeChanged();
  update();
}

void TerminalItem::setFontSize(qreal size) {
  if (qFuzzyCompare(m_fontSize, size)) return;
  m_fontSize = size;
  m_font = QFont(m_fontFamily, size);
  updateCellGeometry();
  themeChanged();
  update();
}

void TerminalItem::setForeground(const QColor &color) {
  if (m_foreground == color) return;
  m_foreground = color;
  themeChanged();
  update();
}

void TerminalItem::setBackground(const QColor &color) {
  if (m_background == color) return;
  m_background = color;
  themeChanged();
  update();
}

void TerminalItem::setOpacity(qreal opacity) {
  if (qFuzzyCompare(m_opacity, opacity)) return;
  m_opacity = opacity;
  opacityChanged();
  update();
}

void TerminalItem::setEnabled(bool enabled) {
  if (m_enabled == enabled) return;
  m_enabled = enabled;
  enabledChanged();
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

  ghostty_check(ghostty_render_state_new(nullptr, &m_renderState), "ghostty_render_state_new");
  ghostty_check(ghostty_key_encoder_new(nullptr, &m_keyEncoder), "ghostty_key_encoder_new");
  ghostty_check(ghostty_mouse_encoder_new(nullptr, &m_mouseEncoder), "ghostty_mouse_encoder_new");

  int slave_fd = -1;
  if (pty_open(&m_ptyMasterFd, &slave_fd, &m_ptyPid, m_shell.toLocal8Bit().constData()) != 0) {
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

  m_running = true;
  m_readerThread = std::thread(&TerminalItem::ptyReaderLoop, this);
}

void TerminalItem::stop() {
  if (!m_running) return;
  m_running = false;

  if (m_readerThread.joinable()) {
    int fd;
    {
      std::lock_guard<std::mutex> lock(m_ptyMutex);
      fd = m_ptyMasterFd;
      m_ptyMasterFd = -1;
    }
    if (fd >= 0) close(fd);
    m_readerThread.join();
  }

  if (m_ptyPid > 0) {
    kill(m_ptyPid, SIGTERM);
    int status;
    waitpid(m_ptyPid, &status, WNOHANG);
    m_ptyPid = -1;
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
}

void TerminalItem::ptyReaderLoop() {
  char buf[4096];
  while (m_running) {
    int fd;
    {
      std::lock_guard<std::mutex> lock(m_ptyMutex);
      fd = m_ptyMasterFd;
    }
    if (fd < 0) break;

    ssize_t n = read(fd, buf, sizeof(buf));
    if (n > 0) {
      {
        std::lock_guard<std::mutex> lock(m_terminalMutex);
        ghostty_terminal_vt_write(m_terminal, (const uint8_t *)buf, (size_t)n);
      }
      // The GUI paint thread owns render-state updates and row iteration;
      // asking it to repaint here is enough (no cross-thread render-state
      // access, which would race with paint).
      QMetaObject::invokeMethod(this, "update", Qt::QueuedConnection);
    } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
      break;
    }
    usleep(1000);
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
    std::lock_guard<std::mutex> lock(m_terminalMutex);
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
  QFontMetricsF fm(m_font);
  m_cellWidth = qMax(4.0, fm.horizontalAdvance(QLatin1Char('x')) * 1.15);
  m_cellHeight = qMax(8.0, fm.lineSpacing());

  if (m_enabled && width() > 0 && height() > 0) {
    int newCols = qMax(1, (int)(width() / m_cellWidth));
    int newRows = qMax(1, (int)(height() / m_cellHeight));
    resizeTerminal(newCols, newRows);
  }
}

void TerminalItem::clearError() { m_lastError.clear(); errorChanged(); }

void TerminalItem::setError(const QString &err) {
  m_lastError = err;
  errorChanged();
}

static QColor ghosttyColorToQColor(const GhosttyColorRgb &color) {
  return QColor(color.r, color.g, color.b);
}

void TerminalItem::paint(QPainter *painter) {
  painter->setOpacity(m_opacity);

  if (!m_enabled || !m_terminal || !m_renderState) {
    painter->fillRect(boundingRect(), m_background);
    if (!m_lastError.isEmpty()) {
      painter->setPen(m_foreground);
      painter->drawText(boundingRect(), Qt::AlignCenter, m_lastError);
    }
    return;
  }

  painter->fillRect(boundingRect(), m_background);

  if (m_cols <= 0 || m_rows <= 0 || m_cellWidth <= 0 || m_cellHeight <= 0) return;

  // Update render state from terminal. The GUI thread is the only caller of
  // update/iterate, so the snapshot stays valid while we draw this frame.
  {
    std::lock_guard<std::mutex> lock(m_terminalMutex);
    ghostty_render_state_update(m_renderState, m_terminal);
  }

  // The row iterator must be allocated first and then populated by the render
  // state; ghostty_render_state_get() does not allocate it. Passing a null
  // handle returns GHOSTTY_INVALID_VALUE, which used to make paint() bail
  // before drawing any cells.
  GhosttyRenderStateRowIterator iter = nullptr;
  GhosttyResult r = ghostty_render_state_row_iterator_new(nullptr, &iter);
  if (r != GHOSTTY_SUCCESS || !iter) return;
  r = ghostty_render_state_get(
    m_renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iter);
  if (r != GHOSTTY_SUCCESS) {
    ghostty_render_state_row_iterator_free(iter);
    return;
  }

  GhosttyRenderStateRowCells cells = nullptr;
  ghostty_render_state_row_cells_new(nullptr, &cells);

  QFont font(m_fontFamily, m_fontSize);

  // Redraw every row each frame. QQuickPaintedItem repaints from scratch, so
  // skipping clean rows would erase previously drawn text on frames where no
  // new PTY data arrived (the render state's dirty flags are already cleared).
  while (ghostty_render_state_row_iterator_next(iter)) {
    // Get row viewport y position
    int rowY = 0;
    ghostty_render_state_row_get(iter, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &rowY);

    // Populate cells for this row
    ghostty_render_state_row_get(iter, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells);

    qreal y = rowY * m_cellHeight;
    int col = 0;

    // Iterate cells in this row
    ghostty_render_state_row_cells_next(cells);
    do {
      // Get cell text (UTF-8)
      GhosttyBuffer buf = {nullptr, 0, 0};
      uint8_t textBuf[32];
      buf.ptr = textBuf;
      buf.cap = sizeof(textBuf);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buf);

      if (buf.len == 0) {
        col++;
        continue;
      }

      QString text = QString::fromUtf8((const char *)textBuf, buf.len);

      // Get cell style
      GhosttyStyle style;
      ghostty_style_default(&style);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style);

      // Get colors (may return GHOSTTY_INVALID_VALUE for default cells)
      GhosttyColorRgb fgColor = {0, 0, 0};
      GhosttyColorRgb bgColor = {0, 0, 0};
      bool hasFg = (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fgColor) == GHOSTTY_SUCCESS);
      bool hasBg = (ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bgColor) == GHOSTTY_SUCCESS);

      QColor cellBg = hasBg ? ghosttyColorToQColor(bgColor) : m_background;
      QColor cellFg = hasFg ? ghosttyColorToQColor(fgColor) : m_foreground;

      bool selected = false;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected);

      // Compute cell rect
      qreal x = col * m_cellWidth;
      qreal w = m_cellWidth;
      qreal h = m_cellHeight;

      // Selection: invert colors
      if (selected) {
        qSwap(cellBg, cellFg);
      }

      // Apply bold/faint adjustments
      if (style.bold) {
        QFont boldFont = font;
        boldFont.setBold(true);
        painter->setFont(boldFont);
      } else {
        painter->setFont(font);
      }

      // Draw cell background
      painter->fillRect(x, y, w, h, cellBg);

      // Draw cell text
      painter->setPen(cellFg);
      painter->drawText(x, y, w, h,
        Qt::AlignLeft | Qt::AlignVCenter, text);

      col++;
    } while (ghostty_render_state_row_cells_next(cells));
  }

  ghostty_render_state_row_cells_free(cells);
  ghostty_render_state_row_iterator_free(iter);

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
    focusedChanged();
    encodeFocus(true);
    return true;
  } else if (event->type() == QEvent::FocusOut) {
    m_focused = false;
    focusedChanged();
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
  encodeKey(event->key(), printableKeyText(event->key(), event->text()),
            qtModsToBits(event->modifiers()), true);
}

void TerminalItem::keyReleaseEvent(QKeyEvent *event) {
  encodeKey(event->key(), printableKeyText(event->key(), event->text()),
            qtModsToBits(event->modifiers()), false);
}

void TerminalItem::keyPress(int key, int mods, bool pressed, bool repeat) {
  Q_UNUSED(repeat);
  encodeKey(key, printableKeyText(key, QString()), mods, pressed);
}

void TerminalItem::keyRelease(int key, int mods, bool pressed) {
  Q_UNUSED(pressed);
  encodeKey(key, printableKeyText(key, QString()), mods, false);
}

void TerminalItem::encodeKey(int key, const QString &text, int mods, bool pressed) {
  if (!m_terminal || !m_keyEncoder || !m_running) return;

  {
    std::lock_guard<std::mutex> lock(m_terminalMutex);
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

void TerminalItem::mousePress(qreal x, qreal y, int button, int mods) {
  Q_UNUSED(mods);
  if (!m_terminal || !m_mouseEncoder || !m_running) return;
  {
    std::lock_guard<std::mutex> lock(m_terminalMutex);
    ghostty_mouse_encoder_setopt_from_terminal(m_mouseEncoder, m_terminal);
  }

  GhosttyMouseEvent event = nullptr;
  ghostty_mouse_event_new(nullptr, &event);
  ghostty_mouse_event_set_action(event, GHOSTTY_MOUSE_ACTION_PRESS);

  GhosttyMouseButton gbutton = GHOSTTY_MOUSE_BUTTON_LEFT;
  switch (button) {
    case Qt::RightButton: gbutton = GHOSTTY_MOUSE_BUTTON_RIGHT; break;
    case Qt::MiddleButton: gbutton = GHOSTTY_MOUSE_BUTTON_MIDDLE; break;
    default: gbutton = GHOSTTY_MOUSE_BUTTON_LEFT; break;
  }
  ghostty_mouse_event_set_button(event, gbutton);

  char buf[64];
  size_t written = 0;
  ghostty_mouse_encoder_encode(m_mouseEncoder, event, buf, sizeof(buf), &written);
  if (written > 0) ptyWrite(buf, written);

  ghostty_mouse_event_free(event);
  setFocus(true);
}

void TerminalItem::mouseRelease(qreal x, qreal y, int button, int mods) {
  Q_UNUSED(mods);
  if (!m_terminal || !m_mouseEncoder || !m_running) return;
  {
    std::lock_guard<std::mutex> lock(m_terminalMutex);
    ghostty_mouse_encoder_setopt_from_terminal(m_mouseEncoder, m_terminal);
  }

  GhosttyMouseEvent event = nullptr;
  ghostty_mouse_event_new(nullptr, &event);
  ghostty_mouse_event_set_action(event, GHOSTTY_MOUSE_ACTION_RELEASE);

  GhosttyMouseButton gbutton = GHOSTTY_MOUSE_BUTTON_LEFT;
  switch (button) {
    case Qt::RightButton: gbutton = GHOSTTY_MOUSE_BUTTON_RIGHT; break;
    case Qt::MiddleButton: gbutton = GHOSTTY_MOUSE_BUTTON_MIDDLE; break;
    default: gbutton = GHOSTTY_MOUSE_BUTTON_LEFT; break;
  }
  ghostty_mouse_event_set_button(event, gbutton);

  char buf[64];
  size_t written = 0;
  ghostty_mouse_encoder_encode(m_mouseEncoder, event, buf, sizeof(buf), &written);
  if (written > 0) ptyWrite(buf, written);

  ghostty_mouse_event_free(event);
}

void TerminalItem::mouseWheel(qreal x, qreal y, qreal deltaX, qreal deltaY) {
  Q_UNUSED(x); Q_UNUSED(y); Q_UNUSED(deltaX);
  if (!m_terminal || !m_mouseEncoder || !m_running) return;
  {
    std::lock_guard<std::mutex> lock(m_terminalMutex);
    ghostty_mouse_encoder_setopt_from_terminal(m_mouseEncoder, m_terminal);
  }

  GhosttyMouseEvent event = nullptr;
  ghostty_mouse_event_new(nullptr, &event);

  if (deltaY < 0) {
    ghostty_mouse_event_set_action(event, GHOSTTY_MOUSE_ACTION_PRESS);
    ghostty_mouse_event_set_button(event, GHOSTTY_MOUSE_BUTTON_FOUR);
  } else if (deltaY > 0) {
    ghostty_mouse_event_set_action(event, GHOSTTY_MOUSE_ACTION_PRESS);
    ghostty_mouse_event_set_button(event, GHOSTTY_MOUSE_BUTTON_FIVE);
  } else {
    ghostty_mouse_event_free(event);
    return;
  }

  char buf[64];
  size_t written = 0;
  ghostty_mouse_encoder_encode(m_mouseEncoder, event, buf, sizeof(buf), &written);
  if (written > 0) ptyWrite(buf, written);

  ghostty_mouse_event_free(event);
}

void TerminalItem::pasteText(const QString &text) {
  if (!m_terminal || !m_running) return;
  QByteArray bracketed = "\x1b[200~" + text.toUtf8() + "\x1b[201~";
  ptyWrite(bracketed.constData(), bracketed.size());
}

void TerminalItem::focusIn() {
  m_focused = true;
  focusedChanged();
  setFocus(true);
  encodeFocus(true);
}

void TerminalItem::focusOut() {
  m_focused = false;
  focusedChanged();
  encodeFocus(false);
}
