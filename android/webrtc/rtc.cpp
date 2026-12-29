// The phone's end of a browser's WebRTC connection: libdatachannel behind app.contigua.web.NativeRtc.
// One connection per offer, three channels agreed beforehand, no media and no server of anyone's (docs/PROTOCOL.md "Channels").
#include <jni.h>
#include <rtc/rtc.hpp>

#include <array>
#include <chrono>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <string>

using namespace std::chrono_literals;

namespace {

JavaVM *vm = nullptr;
jmethodID onDescribed, onOpened, onData, onClosed;

/// The library's own threads, attached to Java the first time they call it and let go when they end.
JNIEnv *env() {
	struct Attached {
		JNIEnv *env = nullptr;
		bool ours = false;
		Attached() {
			if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) == JNI_OK) return;
#ifdef __ANDROID__
			ours = vm->AttachCurrentThreadAsDaemon(&env, nullptr) == JNI_OK;
#else
			ours = vm->AttachCurrentThreadAsDaemon(reinterpret_cast<void **>(&env), nullptr) == JNI_OK;
#endif
		}
		~Attached() {
			if (ours) vm->DetachCurrentThread();
		}
	};
	thread_local Attached attached;
	return attached.env;
}

struct Peer {
	std::unique_ptr<rtc::PeerConnection> pc;
	std::array<std::shared_ptr<rtc::DataChannel>, 3> channels;
	jobject events = nullptr;
	std::mutex lock;
	std::condition_variable room;
	int open = 0;
	bool over = false;

	~Peer() {
		pc.reset();
		if (events) env()->DeleteGlobalRef(events);
	}

	template <typename... A> void tell(jmethodID method, A... args) {
		JNIEnv *e = env();
		e->CallVoidMethod(events, method, args...);
		if (e->ExceptionCheck()) e->ExceptionClear();
	}

	void end() {
		{
			std::lock_guard guard(lock);
			if (over) return;
			over = true;
		}
		room.notify_all();
		tell(onClosed);
	}

	size_t held() const {
		size_t sum = 0;
		for (auto &c : channels) if (c) sum += c->bufferedAmount();
		return sum;
	}
};

std::mutex peersLock;
std::map<jlong, std::shared_ptr<Peer>> peers;
jlong lastPeer = 0;

std::shared_ptr<Peer> find(jlong id) {
	std::lock_guard guard(peersLock);
	auto at = peers.find(id);
	return at == peers.end() ? nullptr : at->second;
}

void fail(JNIEnv *e) { e->ThrowNew(e->FindClass("java/io/IOException"), "webrtc"); }

jlong answer(JNIEnv *e, jclass, jstring offer, jobject events) {
	auto peer = std::make_shared<Peer>();
	peer->events = e->NewGlobalRef(events);
	const char *text = e->GetStringUTFChars(offer, nullptr);
	std::string sdp(text);
	e->ReleaseStringUTFChars(offer, text);
	std::weak_ptr<Peer> weak = peer;
	try {
		rtc::Configuration config;
		config.disableAutoNegotiation = true;
		config.maxMessageSize = 64 * 1024;
		peer->pc = std::make_unique<rtc::PeerConnection>(config);
		peer->pc->onGatheringStateChange([weak](rtc::PeerConnection::GatheringState state) {
			auto p = weak.lock();
			if (!p || state != rtc::PeerConnection::GatheringState::Complete) return;
			if (auto description = p->pc->localDescription()) {
				JNIEnv *e = env();
				jstring s = e->NewStringUTF(std::string(*description).c_str());
				p->tell(onDescribed, s);
				e->DeleteLocalRef(s);
			}
		});
		peer->pc->onStateChange([weak](rtc::PeerConnection::State state) {
			auto p = weak.lock();
			if (p && (state == rtc::PeerConnection::State::Failed || state == rtc::PeerConnection::State::Closed)) p->end();
		});
		peer->pc->setRemoteDescription(rtc::Description(sdp, rtc::Description::Type::Offer));
		const char *names[] = {"ctl", "video", "audio"};
		for (int i = 0; i < 3; i++) {
			rtc::DataChannelInit how;
			how.negotiated = true;
			how.id = static_cast<uint16_t>(i);
			if (i == 2) {
				how.reliability.unordered = true;
				how.reliability.maxPacketLifeTime = 60ms;
			}
			auto channel = peer->pc->createDataChannel(names[i], how);
			channel->setBufferedAmountLowThreshold(16 * 1024);
			channel->onBufferedAmountLow([weak] { if (auto p = weak.lock()) p->room.notify_all(); });
			channel->onOpen([weak] {
				auto p = weak.lock();
				if (!p) return;
				bool all;
				{
					std::lock_guard guard(p->lock);
					all = ++p->open == 3;
				}
				if (all) p->tell(onOpened);
			});
			channel->onClosed([weak] { if (auto p = weak.lock()) p->end(); });
			channel->onMessage([weak, i](rtc::message_variant message) {
				auto p = weak.lock();
				auto *bytes = std::get_if<rtc::binary>(&message);
				if (!p || !bytes) return;
				JNIEnv *e = env();
				jbyteArray array = e->NewByteArray(static_cast<jsize>(bytes->size()));
				if (!array) return e->ExceptionClear();
				e->SetByteArrayRegion(array, 0, static_cast<jsize>(bytes->size()), reinterpret_cast<const jbyte *>(bytes->data()));
				p->tell(onData, static_cast<jint>(i), array);
				e->DeleteLocalRef(array);
			});
			peer->channels[i] = channel;
		}
		peer->pc->setLocalDescription(rtc::Description::Type::Answer);
	} catch (const std::exception &) {
		fail(e);
		return 0;
	}
	std::lock_guard guard(peersLock);
	peers[++lastPeer] = peer;
	return lastPeer;
}

jboolean drained(JNIEnv *, jclass, jlong id, jint below) {
	auto p = find(id);
	if (!p) return JNI_FALSE;
	std::unique_lock guard(p->lock);
	// The library tells when it falls below its threshold; the short wait covers what it misses.
	while (!p->over && p->held() > static_cast<size_t>(below)) p->room.wait_for(guard, 5ms);
	return !p->over;
}

jboolean send(JNIEnv *e, jclass, jlong id, jint channel, jbyteArray bytes, jint offset, jint length) {
	auto p = find(id);
	if (!p || channel < 0 || channel > 2 || length <= 0) return JNI_FALSE;
	rtc::binary data(static_cast<size_t>(length));
	e->GetByteArrayRegion(bytes, offset, length, reinterpret_cast<jbyte *>(data.data()));
	if (e->ExceptionCheck()) return JNI_FALSE;
	try {
		p->channels[channel]->send(std::move(data));
		return JNI_TRUE;
	} catch (const std::exception &) {
		return JNI_FALSE;
	}
}

jstring remote(JNIEnv *e, jclass, jlong id) {
	auto p = find(id);
	rtc::Candidate ours, theirs;
	if (!p || !p->pc->getSelectedCandidatePair(&ours, &theirs)) return nullptr;
	auto address = theirs.address();
	return address ? e->NewStringUTF(address->c_str()) : nullptr;
}

void close(JNIEnv *, jclass, jlong id) {
	std::shared_ptr<Peer> p;
	{
		std::lock_guard guard(peersLock);
		auto at = peers.find(id);
		if (at == peers.end()) return;
		p = at->second;
		peers.erase(at);
	}
	{
		std::lock_guard guard(p->lock);
		p->over = true;
	}
	p->room.notify_all();
	p->pc->close();
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *java, void *) {
	vm = java;
	JNIEnv *e = env();
	jclass events = e->FindClass("app/contigua/web/RtcEvents");
	jclass self = e->FindClass("app/contigua/web/NativeRtc");
	if (!events || !self) return JNI_ERR;
	onDescribed = e->GetMethodID(events, "described", "(Ljava/lang/String;)V");
	onOpened = e->GetMethodID(events, "opened", "()V");
	onData = e->GetMethodID(events, "data", "(I[B)V");
	onClosed = e->GetMethodID(events, "closed", "()V");
	const JNINativeMethod methods[] = {
	    {const_cast<char *>("open"), const_cast<char *>("(Ljava/lang/String;Lapp/contigua/web/RtcEvents;)J"), reinterpret_cast<void *>(answer)},
	    {const_cast<char *>("drained"), const_cast<char *>("(JI)Z"), reinterpret_cast<void *>(drained)},
	    {const_cast<char *>("send"), const_cast<char *>("(JI[BII)Z"), reinterpret_cast<void *>(send)},
	    {const_cast<char *>("remote"), const_cast<char *>("(J)Ljava/lang/String;"), reinterpret_cast<void *>(remote)},
	    {const_cast<char *>("close"), const_cast<char *>("(J)V"), reinterpret_cast<void *>(close)},
	};
	if (!onDescribed || !onOpened || !onData || !onClosed || e->RegisterNatives(self, methods, 5) != JNI_OK) return JNI_ERR;
	rtc::InitLogger(rtc::LogLevel::None);
	// The library's own buffer hides a slow link from the phone's rate control (docs/design/web-client.md §7).
	rtc::SctpSettings sctp;
	sctp.sendBufferSize = 64 * 1024;
	rtc::SetSctpSettings(sctp);
	return JNI_VERSION_1_6;
}
