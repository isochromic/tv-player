package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.PhoneImport
import kotlinx.coroutines.delay

/**
 * Settings → Import from phone. Shows a QR code for the Kroma iPhone app (or the Camera app) to
 * scan; the phone then sends its saved playlists over the home network.
 */
@Composable
fun PhoneImportScreen(vm: AppViewModel) {
    val doneFocus = remember { FocusRequester() }
    BackHandler { vm.closePhoneImport() }
    LaunchedEffect(Unit) {
        delay(100)
        runCatching { doneFocus.requestFocus() }
    }
    val address = vm.phoneImportAddress
    val code = vm.phoneImportCode
    val qr = remember(address, code) {
        if (address == null) null else PhoneImport.qrBitmap(PhoneImport.link(address, code)).asImageBitmap()
    }

    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(Modifier.width(900.dp)) {
            ScreenTitle("Import from phone", "Bring over your playlists, logins, favorites, teams and channel groups from Kroma on your iPhone or Mac.")
            Row(horizontalArrangement = Arrangement.spacedBy(40.dp), verticalAlignment = Alignment.Top) {
                Box(
                    Modifier
                        .size(300.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(if (qr != null) Color.White else AppColors.Card),
                    contentAlignment = Alignment.Center,
                ) {
                    if (qr != null) {
                        Image(
                            qr,
                            contentDescription = "QR code",
                            filterQuality = FilterQuality.None,
                            modifier = Modifier.size(280.dp),
                        )
                    } else {
                        Text("No network", fontSize = 18.sp, color = AppColors.TextDim)
                    }
                }
                Column(Modifier.weight(1f)) {
                    Step("1", "On your iPhone, open Kroma → Settings → Send to TV, then scan this code. The Camera app works too.")
                    Step("2", "Pick what to send and tap Send.")
                    Step("3", "They show up here right away. Keep this screen open until then.")
                    if (address != null) {
                        Spacer(Modifier.height(10.dp))
                        DimText("On a Mac, or without a camera, type these instead:", size = 14)
                        Spacer(Modifier.height(8.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                            Detail("Address", address)
                            Detail("Code", PhoneImport.displayCode(code))
                        }
                    }
                    Spacer(Modifier.height(22.dp))
                    Text(
                        vm.phoneImportStatus,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.Medium,
                        color = if (vm.phoneImportDone) AppColors.Highlight else AppColors.Text,
                    )
                    Spacer(Modifier.height(22.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        TvButton("Done", onClick = { vm.closePhoneImport() }, modifier = Modifier.focusRequester(doneFocus))
                        if (address == null || vm.phoneImportDone) {
                            TvButton(if (address == null) "Try again" else "Send more", onClick = { vm.startPhoneReceiver() })
                        }
                    }
                }
            }
            Spacer(Modifier.height(26.dp))
            DimText("Your phone and this TV need to be on the same Wi‑Fi. Nothing goes through the internet, and only someone who can see this screen can send anything.")
        }
    }
}

@Composable
private fun Step(n: String, text: String) {
    Row(Modifier.padding(bottom = 14.dp), verticalAlignment = Alignment.Top) {
        Box(
            Modifier.size(28.dp).clip(RoundedCornerShape(50)).background(AppColors.Accent.copy(alpha = 0.18f)),
            contentAlignment = Alignment.Center,
        ) {
            Text(n, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Accent)
        }
        Spacer(Modifier.width(14.dp))
        Text(text, fontSize = 17.sp, color = AppColors.Text, modifier = Modifier.padding(top = 2.dp))
    }
}

@Composable
private fun Detail(label: String, value: String) {
    Column {
        Text(label, fontSize = 13.sp, color = AppColors.TextDim)
        Text(value, fontSize = 22.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, color = AppColors.Text)
    }
}
