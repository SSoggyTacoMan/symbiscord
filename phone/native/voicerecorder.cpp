#include "voicerecorder.h"
#include "native.h"

#include <QtCore/QDateTime>
#include <QtCore/QFile>
#include <QtCore/QStringList>
#include <QtCore/QTimer>
#include <QtCore/QUrl>

static const int MAX_RECORDING_MS = 5 * 60 * 1000;   // the relay converts at most 5 minutes

VoiceRecorder::VoiceRecorder(QObject *parent)
    : QObject(parent), m_source(0), m_recorder(0), m_limit(new QTimer(this)), m_ms(0),
      m_recording(false), m_cancelled(false)
{
    m_limit->setSingleShot(true);
    connect(m_limit, SIGNAL(timeout()), this, SLOT(stop()));
}

VoiceRecorder::~VoiceRecorder()
{
    if (m_recorder) {
        m_recorder->disconnect(this);
        m_recorder->stop();
    }
}

static bool has(const QStringList &list, const char *needle)
{
    foreach (const QString &s, list)
        if (s.contains(QLatin1String(needle), Qt::CaseInsensitive)) return true;
    return false;
}

static QString pick(const QStringList &list, const char *needle)
{
    foreach (const QString &s, list)
        if (s.contains(QLatin1String(needle), Qt::CaseInsensitive)) return s;
    return QString();
}

void VoiceRecorder::setup()
{
    if (m_recorder) return;
    m_source = new QAudioCaptureSource(this);
    m_recorder = new QMediaRecorder(m_source, this);
    connect(m_recorder, SIGNAL(stateChanged(QMediaRecorder::State)), this, SLOT(stateChanged()));
    connect(m_recorder, SIGNAL(error(QMediaRecorder::Error)), this, SLOT(failed()));
    connect(m_recorder, SIGNAL(durationChanged(qint64)), this, SLOT(durationChanged(qint64)));
}

void VoiceRecorder::start()
{
    if (m_recording) return;
    setup();
    m_error.clear();
    m_cancelled = false;
    m_ms = 0;

    // Best format the phone offers. Names differ between backends, so match loosely.
    // QtMobility 1.1 lists codecs on the recorder, not on the capture source.
    const QStringList codecs = m_recorder->supportedAudioCodecs();
    const QStringList containers = m_recorder->supportedContainers();
    QString codec, container, ext;
    if (has(codecs, "aac") && (has(containers, "mp4") || has(containers, "m4a"))) {
        codec = pick(codecs, "aac");
        container = has(containers, "mp4") ? pick(containers, "mp4") : pick(containers, "m4a");
        ext = QLatin1String("m4a");
    } else if (has(codecs, "amr") && has(containers, "amr")) {
        codec = pick(codecs, "amr");
        container = pick(containers, "amr");
        ext = QLatin1String("amr");
    } else {
        codec = pick(codecs, "pcm");
        container = pick(containers, "wav");
        ext = QLatin1String("wav");
    }
    QAudioEncoderSettings audio;
    if (!codec.isEmpty()) audio.setCodec(codec);
    audio.setChannelCount(1);
    audio.setQuality(QtMultimediaKit::NormalQuality);
    m_recorder->setEncodingSettings(audio, QVideoEncoderSettings(), container);

    m_path = Native::voiceFolder() + QLatin1String("/rec-")
             + QString::number(QDateTime::currentDateTime().toTime_t()) + QLatin1Char('.') + ext;
    QFile::remove(m_path);
    m_recorder->setOutputLocation(QUrl::fromLocalFile(m_path));
    m_recorder->record();
    m_recording = true;
    m_limit->start(MAX_RECORDING_MS);
    emit changed();
}

void VoiceRecorder::stop()
{
    if (!m_recording) return;
    m_limit->stop();
    m_recorder->stop();          // stateChanged -> StoppedState finishes it
}

void VoiceRecorder::cancel()
{
    if (!m_recording) return;
    m_cancelled = true;
    stop();
}

void VoiceRecorder::durationChanged(qint64 ms)
{
    const bool tick = ms / 1000 != m_ms / 1000;
    m_ms = ms;
    if (tick) emit changed();
}

void VoiceRecorder::stateChanged()
{
    if (!m_recorder || m_recorder->state() != QMediaRecorder::StoppedState || !m_recording) return;
    m_recording = false;
    m_limit->stop();
    const QString path = m_path;
    if (m_cancelled || !QFile::exists(path) || QFile(path).size() == 0) {
        QFile::remove(path);
        if (!m_cancelled && m_error.isEmpty()) m_error = QLatin1String("Nothing was recorded.");
        emit changed();
        return;
    }
    emit changed();
    emit finished(path, (int)m_ms);
}

void VoiceRecorder::failed()
{
    m_error = QLatin1String("Recording failed: ") + (m_recorder ? m_recorder->errorString() : QString());
    m_limit->stop();
    if (m_recording) {
        m_recording = false;
        QFile::remove(m_path);
    }
    emit changed();
}
