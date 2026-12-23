package io.github.isochromic.tv.data

import java.util.UUID

// Shuffle that can be picked up again, on this device or another one. Same rules as iOS
// OrkaCore/ShuffleOrder.swift; both must sort the same way, or a show would change order between devices.
//
// The order isn't saved as a list: each show keeps a short seed, and the episodes are sorted by a hash of
// seed + episode id. The same seed gives the same order everywhere, and an episode added to the server later
// just takes a place in it. Where you are in the order is simply the episode you're on.

/** Whether a show is being shuffled, and in which order. */
data class ShuffleMark(
    val seed: String,
    /** False once an episode was picked by hand (the show plays in its normal order again). */
    val on: Boolean,
    /** The newest mark wins between devices. */
    val updatedMs: Long,
) {
    /** As kept in Prefs and on a Jellyfin server: "1|<seed>|<milliseconds since 1970>". */
    val encoded: String get() = "${if (on) 1 else 0}|$seed|$updatedMs"

    companion object {
        fun fresh(nowMs: Long = System.currentTimeMillis()) =
            ShuffleMark(UUID.randomUUID().toString().replace("-", "").take(12), true, nowMs)

        fun decode(s: String?): ShuffleMark? {
            val parts = s?.split("|") ?: return null
            if (parts.size != 3 || (parts[0] != "1" && parts[0] != "0")) return null
            return ShuffleMark(parts[1], parts[0] == "1", parts[2].toLongOrNull() ?: return null)
        }

        /** Of this device's mark and another's: the newer one. */
        fun newer(a: ShuffleMark?, b: ShuffleMark?): ShuffleMark? = when {
            a == null -> b
            b == null -> a
            b.updatedMs > a.updatedMs -> b
            else -> a
        }
    }
}

object ShuffleOrder {
    /** FNV-1a over "<seed>:<id>", then mixed so ids that differ by one character land far apart. */
    fun rank(id: String, seed: String): ULong {
        var h = 0xcbf29ce484222325uL
        for (b in "$seed:$id".toByteArray(Charsets.UTF_8)) {
            h = h xor b.toUByte().toULong()
            h *= 0x00000100000001b3uL
        }
        h = h xor (h shr 33)
        h *= 0xff51afd7ed558ccduL
        h = h xor (h shr 33)
        h *= 0xc4ceb9fe1a85ec53uL
        return h xor (h shr 33)
    }

    /** The items in this seed's order (repeated ids dropped). */
    fun <T> sorted(items: List<T>, seed: String, id: (T) -> String): List<T> =
        items.distinctBy(id)
            .map { rank(id(it), seed) to it }
            .sortedWith(compareBy<Pair<ULong, T>> { it.first }.thenBy { id(it.second) })
            .map { it.second }
}
