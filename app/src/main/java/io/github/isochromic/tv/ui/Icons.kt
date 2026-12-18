package io.github.isochromic.tv.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp
import io.github.isochromic.tv.Section

/** Simple line icons (24x24, 2px stroke). Tinted by the Icon that draws them. */
private fun lineIcon(name: String, vararg paths: String): ImageVector {
    val b = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
    for (p in paths) {
        b.addPath(
            pathData = addPathNodes(p),
            stroke = SolidColor(Color.White),
            strokeLineWidth = 2f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
        )
    }
    return b.build()
}

object OrkaIcons {
    val Home = lineIcon(
        "Home",
        "M3,11 L12,3.5 L21,11",
        "M5.5,9.5 V19 A1.5,1.5 0 0 0 7,20.5 H17 A1.5,1.5 0 0 0 18.5,19 V9.5",
        "M10,20.5 V14.5 H14 V20.5",
    )
    /** Solid play triangle (the Watch buttons). */
    val PlayFilled: ImageVector = ImageVector.Builder("PlayFilled", 24.dp, 24.dp, 24f, 24f)
        .addPath(pathData = addPathNodes("M7,4.5 L20,12 L7,19.5 Z"), fill = SolidColor(Color.White))
        .build()
    val LiveTv = lineIcon(
        "LiveTv",
        "M4,7 H20 A2,2 0 0 1 22,9 V18 A2,2 0 0 1 20,20 H4 A2,2 0 0 1 2,18 V9 A2,2 0 0 1 4,7 Z",
        "M8,3 L12,7 L16,3",
    )
    val Guide = lineIcon(
        "Guide",
        "M5,4 H19 A2,2 0 0 1 21,6 V18 A2,2 0 0 1 19,20 H5 A2,2 0 0 1 3,18 V6 A2,2 0 0 1 5,4 Z",
        "M3,10 H21",
        "M3,15 H21",
        "M9,10 V20",
        "M15,4 V10",
    )
    /** A basketball: the ball, two crossing seams and the two curved side seams. */
    val Sports = lineIcon(
        "Sports",
        "M12,3 A9,9 0 1 1 11.99,3 Z",
        "M5.65,5.65 L18.35,18.35",
        "M5.65,18.35 L18.35,5.65",
        "M12,3 A9,9 0 0 0 21,12",
        "M3,12 A9,9 0 0 1 12,21",
    )
    val Movies = lineIcon(
        "Movies",
        "M5,3.5 H19 A1.5,1.5 0 0 1 20.5,5 V19 A1.5,1.5 0 0 1 19,20.5 H5 A1.5,1.5 0 0 1 3.5,19 V5 A1.5,1.5 0 0 1 5,3.5 Z",
        "M7.5,3.5 V20.5",
        "M16.5,3.5 V20.5",
        "M3.5,9 H7.5", "M3.5,15 H7.5",
        "M16.5,9 H20.5", "M16.5,15 H20.5",
    )
    val Downloads = lineIcon(
        "Downloads",
        "M12,3.5 V15",
        "M7,10.5 L12,15.5 L17,10.5",
        "M4,20 H20",
    )
    val Shows = lineIcon(
        "Shows",
        "M4,5 H20 A2,2 0 0 1 22,7 V16 A2,2 0 0 1 20,18 H4 A2,2 0 0 1 2,16 V7 A2,2 0 0 1 4,5 Z",
        "M8,21 H16",
        "M10,9 L15,11.5 L10,14 Z",
    )
    /** A Jellyfin library that isn't Movies or Shows (home videos, music videos...). */
    val Library = lineIcon(
        "Library",
        "M3,7 A2,2 0 0 1 5,5 H9 L11,7 H19 A2,2 0 0 1 21,9 V17 A2,2 0 0 1 19,19 H5 A2,2 0 0 1 3,17 Z",
    )
    val VideoCamera = lineIcon(
        "VideoCamera",
        "M3,7 H15 V17 H3 Z",
        "M15,10.5 L21,7 V17 L15,13.5",
    )
    val MusicNote = lineIcon(
        "MusicNote",
        "M9,18 V5 L20,3 V16",
        "M9,18 A3,3 0 1 1 3,18 A3,3 0 1 1 9,18 Z",
        "M20,16 A3,3 0 1 1 14,16 A3,3 0 1 1 20,16 Z",
    )

    fun library(collectionType: String?): ImageVector = when (collectionType) {
        "movies" -> Movies
        "tvshows" -> Shows
        "homevideos" -> VideoCamera
        "musicvideos", "music" -> MusicNote
        else -> Library
    }

    val Favorites = lineIcon(
        "Favorites",
        "M12,3 L14.8,8.6 L21,9.5 L16.5,13.9 L17.6,20.1 L12,17.2 L6.4,20.1 L7.5,13.9 L3,9.5 L9.2,8.6 Z",
    )
    val Search = lineIcon(
        "Search",
        "M10.5,4 A6.5,6.5 0 1 1 10.49,4 Z",
        "M15.5,15.5 L21,21",
    )
    /** A gear: eight teeth around a round hole. */
    val Settings = lineIcon(
        "Settings",
        "M18.97,10.21 L21.37,10.45 L21.37,13.55 L18.97,13.79 L18.20,15.67 L19.72,17.54 L17.54,19.72 L15.67,18.20 " +
            "L13.79,18.97 L13.55,21.37 L10.45,21.37 L10.21,18.97 L8.33,18.20 L6.46,19.72 L4.28,17.54 L5.80,15.67 " +
            "L5.03,13.79 L2.63,13.55 L2.63,10.45 L5.03,10.21 L5.80,8.33 L4.28,6.46 L6.46,4.28 L8.33,5.80 " +
            "L10.21,5.03 L10.45,2.63 L13.55,2.63 L13.79,5.03 L15.67,5.80 L17.54,4.28 L19.72,6.46 L18.20,8.33 Z",
        "M12,9 A3,3 0 1 1 11.99,9 Z",
    )

    /** Movies/Shows layout switch: rows (shelves) and grid. */
    val Rows = lineIcon("Rows", "M4,6 H20", "M4,12 H20", "M4,18 H20")
    val Grid = lineIcon(
        "Grid",
        "M4,4 H10 V10 H4 Z", "M14,4 H20 V10 H14 Z", "M4,14 H10 V20 H4 Z", "M14,14 H20 V20 H14 Z",
    )

    val NowPlaying = lineIcon(
        "NowPlaying",
        "M8,5 L19,12 L8,19 Z",
    )

    fun of(s: Section): ImageVector = when (s) {
        Section.HOME -> Home
        Section.GUIDE -> Guide
        Section.SPORTS -> Sports
        Section.MOVIES -> Movies
        Section.SHOWS -> Shows
        Section.LIBRARY -> Library
        Section.DOWNLOADS -> Downloads
        Section.FAVORITES -> Favorites
        Section.SEARCH -> Search
        Section.SETTINGS -> Settings
    }
}
