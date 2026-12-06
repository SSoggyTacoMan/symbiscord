// VoiceRecorder: record a voice message with the phone's microphone (QtMobility
// multimedia). Registered for QML as Symbiscord 1.0 VoiceRecorder.
//
// The file lands in Native::voiceDir() as rec-<time>.<ext>, in the best format the phone
// offers (AAC in MP4, else AMR, else WAV). The relay turns it into a real Discord voice
// message (OGG/Opus + waveform); direct mode sends it as an audio file.

#ifndef SYMBISCORD_VOICERECORDER_H
#define SYMBISCORD_VOICERECORDER_H

#include <QtCore/QObject>
#include <QtCore/QString>
// The real headers, and plain class names: the Qt SDK's Symbian QtMobility (pinned in CI)
// declares these classes in the global namespace even though its QTM_ macros name
// QtMobility. So no QTM_BEGIN_NAMESPACE / QTM_PREPEND_NAMESPACE / QTM_USE_NAMESPACE here or
// in the .cpp: each of them broke the build.
#include <qaudiocapturesource.h>
#include <qmediarecorder.h>

class QTimer;

class VoiceRecorder : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY changed)
    Q_PROPERTY(int seconds READ seconds NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
public:
    explicit VoiceRecorder(QObject *parent = 0);
    ~VoiceRecorder();

    bool recording() const { return m_recording; }
    int seconds() const { return (int)(m_ms / 1000); }
    QString error() const { return m_error; }

    Q_INVOKABLE void start();
    Q_INVOKABLE void stop();     // finished(path, ms) follows once the file is complete
    Q_INVOKABLE void cancel();   // stop and delete the file

signals:
    void changed();
    void finished(const QString &path, int ms);

private slots:
    void stateChanged();
    void failed();
    void durationChanged(qint64 ms);

private:
    void setup();
    QAudioCaptureSource *m_source;
    QMediaRecorder *m_recorder;
    QTimer *m_limit;
    QString m_path;
    QString m_error;
    qint64 m_ms;
    bool m_recording;
    bool m_cancelled;
};

#endif
