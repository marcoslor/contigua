// The phone's end of a browser's WebRTC connection: libdatachannel behind app.contigua.web.NativeRtc.
// One UDP port, listened on for calls whose names Java knows; for each a connection of three channels agreed beforehand, no
// media and no server of anyone's (docs/PROTOCOL.md "Browsers"). libjuice is ICE lite here (juice-lite.patch).
#include <jni.h>
#include <rtc/rtc.hpp>

#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#ifdef __ANDROID__
#include <android/multinetwork.h>
#endif

#include <array>
#include <chrono>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <string>

/// From juice-lite.patch.
extern "C" void (*contigua_mux_socket)(int sock);

using namespace std::chrono_literals;

namespace {

JavaVM *vm = nullptr;
jmethodID onCalled, onOpened, onData, onClosed;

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

std::string text(JNIEnv *e, jstring from) {
	const char *chars = e->GetStringUTFChars(from, nullptr);
	std::string s(chars);
	e->ReleaseStringUTFChars(from, chars);
	return s;
}

/// Android's number for the network the next socket belongs to; 0 for whichever.
uint64_t network = 0;

/// On that network whatever the phone's main one is: a VPN, or the mobile one while the Wi-Fi has no internet. Where Android says
/// no the socket stays as it is, which is right on every phone without those.
void tie(int sock) {
#ifdef __ANDROID__
	if (network != 0) android_setsocknetwork(network, sock);
#else
	(void)sock;
#endif
}

/// The library knows a socket by its port alone, so one that a closing connection still holds, on an address or a network
/// that has gone, would be taken for the new one.
bool unused(uint16_t port) {
	int sock = socket(AF_INET6, SOCK_DGRAM, 0);
	if (sock < 0) return true;
	int no = 0;
	setsockopt(sock, IPPROTO_IPV6, IPV6_V6ONLY, &no, sizeof no);
	sockaddr_in6 any{};
	any.sin6_family = AF_INET6;
	any.sin6_port = htons(port);
	bool ok = bind(sock, reinterpret_cast<sockaddr *>(&any), sizeof any) == 0;
	::close(sock);
	return ok;
}

/// The one port, with the certificate every connection on it shows. Changed only by Java's one deciding thread.
struct Door {
	std::string address;
	uint16_t port;
	std::string certificate, key;
	jobject calls;
	std::unique_ptr<rtc::IceUdpMuxListener> listener;
};
std::unique_ptr<Door> door;

void silence(JNIEnv *e, jclass) {
	if (!door) return;
	door->listener.reset();
	e->DeleteGlobalRef(door->calls);
	door.reset();
}

/// A browser names the call it makes in its first packet; [calls] hears of every packet whose name no connection has yet.
void openDoor(JNIEnv *e, jclass self, jstring address, jint port, jlong handle, jstring certificate, jstring key, jobject calls) {
	silence(e, self);
	if (!unused(static_cast<uint16_t>(port))) return fail(e);
	network = static_cast<uint64_t>(handle);
	auto next = std::make_unique<Door>(Door{text(e, address), static_cast<uint16_t>(port), text(e, certificate), text(e, key), e->NewGlobalRef(calls), nullptr});
	try {
		next->listener = std::make_unique<rtc::IceUdpMuxListener>(next->port, next->address);
		// On the library's thread, with its lock held: Java only passes it on.
		next->listener->OnUnhandledStunRequest([to = next->calls](rtc::IceUdpMuxRequest request) {
			// Names are ours to choose, 24 and at most 256 characters of ASCII; anything else is no call.
			for (auto *name : {&request.localUfrag, &request.remoteUfrag}) {
				if (name->empty() || name->size() > 256) return;
				for (char c : *name) if (c < 0x21 || c > 0x7e) return;
			}
			JNIEnv *e = env();
			jstring ours = e->NewStringUTF(request.localUfrag.c_str()), theirs = e->NewStringUTF(request.remoteUfrag.c_str());
			e->CallVoidMethod(to, onCalled, ours, theirs);
			if (e->ExceptionCheck()) e->ExceptionClear();
			e->DeleteLocalRef(ours);
			e->DeleteLocalRef(theirs);
		});
	} catch (const std::exception &) {
		e->DeleteGlobalRef(next->calls);
		return fail(e);
	}
	door = std::move(next);
}

/// The browser's half of the exchange, which it never sends: its name came with the call, nothing here needs its password, and
/// its certificate is read from the connection (`browser`) and judged by its proof.
std::string offer(const std::string &name) {
	std::string zero = "00";
	for (int i = 1; i < 32; i++) zero += ":00";
	return "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\n"
	       "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\n"
	       "a=ice-ufrag:" + name + "\r\na=ice-pwd:0000000000000000000000\r\na=fingerprint:sha-256 " + zero +
	       "\r\na=setup:actpass\r\na=sctp-port:5000\r\na=max-message-size:65536\r\n";
}

jlong answer(JNIEnv *e, jclass, jstring name, jstring theirs, jstring password, jobject events) {
	if (!door) return fail(e), 0;
	auto peer = std::make_shared<Peer>();
	peer->events = e->NewGlobalRef(events);
	std::weak_ptr<Peer> weak = peer;
	try {
		rtc::LocalDescriptionInit mine;
		mine.iceUfrag = text(e, name);
		mine.icePwd = text(e, password);
		rtc::Configuration config;
		config.enableIceUdpMux = true;
		config.bindAddress = door->address;
		config.portRangeBegin = config.portRangeEnd = door->port;
		config.certificatePemFile = door->certificate;
		config.keyPemFile = door->key;
		config.disableFingerprintVerification = true;
		config.disableAutoNegotiation = true;
		config.maxMessageSize = 64 * 1024;
		peer->pc = std::make_unique<rtc::PeerConnection>(config);
		peer->pc->onStateChange([weak](rtc::PeerConnection::State state) {
			auto p = weak.lock();
			if (p && (state == rtc::PeerConnection::State::Failed || state == rtc::PeerConnection::State::Closed)) p->end();
		});
		peer->pc->setRemoteDescription(rtc::Description(offer(text(e, theirs)), rtc::Description::Type::Offer));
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
		peer->pc->setLocalDescription(rtc::Description::Type::Answer, mine);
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

jboolean sendOn(JNIEnv *e, jclass, jlong id, jint channel, jbyteArray bytes, jint offset, jint length) {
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

/// The SHA-256 fingerprint of the certificate this browser has shown, as the library prints it; null before there is one.
jstring browser(JNIEnv *e, jclass, jlong id) {
	auto p = find(id);
	if (!p) return nullptr;
	auto print = p->pc->remoteFingerprint();
	return print.isValid() && print.algorithm == rtc::CertificateFingerprint::Algorithm::Sha256 ? e->NewStringUTF(print.value.c_str()) : nullptr;
}

void closePeer(JNIEnv *, jclass, jlong id) {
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
	jclass calls = e->FindClass("app/contigua/web/RtcCalls");
	jclass events = e->FindClass("app/contigua/web/RtcEvents");
	jclass self = e->FindClass("app/contigua/web/NativeRtc");
	if (!calls || !events || !self) return JNI_ERR;
	onCalled = e->GetMethodID(calls, "called", "(Ljava/lang/String;Ljava/lang/String;)V");
	onOpened = e->GetMethodID(events, "opened", "()V");
	onData = e->GetMethodID(events, "data", "(I[B)V");
	onClosed = e->GetMethodID(events, "closed", "()V");
	const JNINativeMethod methods[] = {
	    {const_cast<char *>("listen"), const_cast<char *>("(Ljava/lang/String;IJLjava/lang/String;Ljava/lang/String;Lapp/contigua/web/RtcCalls;)V"), reinterpret_cast<void *>(openDoor)},
	    {const_cast<char *>("silence"), const_cast<char *>("()V"), reinterpret_cast<void *>(silence)},
	    {const_cast<char *>("open"), const_cast<char *>("(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Lapp/contigua/web/RtcEvents;)J"), reinterpret_cast<void *>(answer)},
	    {const_cast<char *>("drained"), const_cast<char *>("(JI)Z"), reinterpret_cast<void *>(drained)},
	    {const_cast<char *>("send"), const_cast<char *>("(JI[BII)Z"), reinterpret_cast<void *>(sendOn)},
	    {const_cast<char *>("remote"), const_cast<char *>("(J)Ljava/lang/String;"), reinterpret_cast<void *>(remote)},
	    {const_cast<char *>("browser"), const_cast<char *>("(J)Ljava/lang/String;"), reinterpret_cast<void *>(browser)},
	    {const_cast<char *>("close"), const_cast<char *>("(J)V"), reinterpret_cast<void *>(closePeer)},
	};
	if (!onCalled || !onOpened || !onData || !onClosed || e->RegisterNatives(self, methods, 8) != JNI_OK) return JNI_ERR;
	rtc::InitLogger(rtc::LogLevel::None);
	contigua_mux_socket = tie;
	// The library's own buffer hides a slow link from the phone's rate control (docs/design/web-client.md §7).
	rtc::SctpSettings sctp;
	sctp.sendBufferSize = 64 * 1024;
	rtc::SetSctpSettings(sctp);
	return JNI_VERSION_1_6;
}
