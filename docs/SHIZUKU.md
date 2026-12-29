# Start Shizuku

Contigua opens your phone's apps through Shizuku, a free app that lends other apps some of Android's own tools. No root needed. You set it up once, then start it again after the phone restarts.

You need Android 14 or later, and Wi-Fi.

## The first time

1. **Get Shizuku.** Tap **Get Shizuku** in Contigua, or take it from [shizuku.rikka.app](https://shizuku.rikka.app/).
2. **Turn on Developer options.** In the phone's Settings, find **Build number** and tap it seven times. It is under **About phone**; on a Samsung, under **About phone › Software information**.
3. **Turn on debugging.** In Settings › **Developer options**, turn on **USB debugging** and **Wireless debugging**.
4. **Pair Shizuku with your phone.** In Shizuku, start **Pairing**. Then open **Wireless debugging**, tap **Pair device with pairing code**, and type the code into Shizuku's notification.
5. **Start it.** Back in Shizuku, tap **Start**.
6. **Allow Contigua.** Back in Contigua, tap **Allow**.

## After the phone restarts

Android stops Shizuku every time. Turn on **Wireless debugging** if it is off, open Shizuku and tap **Start**. You don't pair again.

With **Keep running** on in Contigua, that is all: it picks up by itself.

## If something is wrong

| You see | Try |
|---|---|
| Shizuku keeps "Searching for pairing service" | Let Shizuku run in the background, in its battery settings. Check that the phone is on Wi-Fi. |
| Start does nothing | Turn **Wireless debugging** off and on, then tap **Start** again. |
| Shizuku stops by itself | Let it run in the background. Leave **USB debugging** and **Developer options** on. In Developer options, turn on **Disable adb authorization timeout**, and set **Default USB configuration** to **No data transfer**. |
| "The permission of adb is limited" | Xiaomi, POCO: turn on **USB debugging (Security options)**. OPPO, OnePlus: turn off **Permission monitoring**. Meizu: turn off **Flyme payment protection**. All in Developer options. |
| The code can't be typed into the notification | Xiaomi, POCO: in Settings › **Notification shade**, set the style to **Android**. |
| It never starts on GrapheneOS | Settings › **Security**: turn off **Secure app spawning**. |
| Contigua says "Shizuku isn't answering" | Tap **Try again**. If it stays, start Shizuku again. |
| Contigua says "Shizuku is running as root" | Start Shizuku with Wireless debugging instead of root. |

Names of settings differ a little between phones and Android versions. Shizuku's own guide, where most of this table comes from, is at [shizuku.rikka.app/guide/setup](https://shizuku.rikka.app/guide/setup/).

Still stuck? [Open an issue](https://github.com/marcoslor/contigua/issues) with your phone's model and Android version.
