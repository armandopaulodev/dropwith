package com.aptrue.dropwith

import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.lang.ref.WeakReference

/**
 * A janela. O motor Flutter e partilhado com o servico ([DropwithEngine]),
 * por isso fechar a janela nao para o dispositivo.
 */
class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        DropwithEngine.ensure(context)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        DropwithEngine.activity = WeakReference(this)
        // Depois de uma rotacao ou recriacao a partilha ja foi tratada.
        if (savedInstanceState == null) {
            ShareInbox.accept(this, intent)
            openReceived(intent)
        }
    }

    /** Toque na notificacao de ficheiros recebidos: abre-os. */
    private fun openReceived(intent: Intent?) {
        val locations = intent?.getStringArrayListExtra(Opener.EXTRA_OPEN) ?: return
        intent.removeExtra(Opener.EXTRA_OPEN)
        Opener.open(this, locations)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        ShareInbox.accept(this, intent)
        openReceived(intent)
    }

    override fun onDestroy() {
        if (DropwithEngine.activity?.get() === this) DropwithEngine.activity = null
        super.onDestroy()
    }
}
