package com.aptrue.dropwith

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/** Notificacoes: o servico, pedidos (oferta, emparelhamento) e resultados. */
object Notifier {
    private const val CHANNEL_SERVICE = "service"
    private const val CHANNEL_REQUESTS = "requests"
    private const val CHANNEL_RECEIVED = "received"
    private const val CHANNEL_PROGRESS = "progress"
    private const val BRAND = 0xFF2563EB.toInt()
    const val SERVICE_ID = 1
    const val ACTION_ACCEPT = "com.aptrue.dropwith.ACCEPT"
    const val ACTION_DECLINE = "com.aptrue.dropwith.DECLINE"
    const val ACTION_QUIT = "com.aptrue.dropwith.QUIT"
    const val EXTRA_TID = "tid"
    const val EXTRA_ID = "id"

    private fun manager(context: Context) =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = manager(context)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_SERVICE, "Receber em segundo plano", NotificationManager.IMPORTANCE_LOW)
                .apply { setShowBadge(false) },
        )
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_REQUESTS, "Pedidos de outros dispositivos", NotificationManager.IMPORTANCE_HIGH),
        )
        // Importancia alta: aparece por cima do ecra, com som.
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_RECEIVED, "Ficheiros recebidos", NotificationManager.IMPORTANCE_HIGH),
        )
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_PROGRESS, "Transferências em curso", NotificationManager.IMPORTANCE_LOW)
                .apply { setShowBadge(false) },
        )
        // Canal de uma versao anterior, substituido por "received".
        manager.deleteNotificationChannel("transfers")
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context, channel: String): Notification.Builder {
        ensureChannels(context)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channel)
        } else {
            Notification.Builder(context)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_dropwith)
            .setColor(BRAND)
            .setContentIntent(openApp(context))
    }

    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun action(context: Context, action: String, id: Int, tid: String?): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            id,
            Intent(context, ActionReceiver::class.java)
                .setAction(action)
                .putExtra(EXTRA_ID, id)
                .putExtra(EXTRA_TID, tid),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    fun service(context: Context): Notification =
        builder(context, CHANNEL_SERVICE)
            .setContentTitle("DropWith pronto a receber")
            .setContentText("Os dispositivos emparelhados podem enviar-lhe ficheiros.")
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(
                    null, "Sair", action(context, ACTION_QUIT, SERVICE_ID, null),
                ).build(),
            )
            .build()

    fun offer(context: Context, id: Int, tid: String, title: String, text: String) {
        val notification = builder(context, CHANNEL_REQUESTS)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(
                    null, "Recusar", action(context, ACTION_DECLINE, id, tid),
                ).build(),
            )
            .addAction(
                Notification.Action.Builder(
                    null, "Aceitar", action(context, ACTION_ACCEPT, id, tid),
                ).build(),
            )
        show(context, id, notification)
    }

    /** [open]: ficheiros recebidos que o toque na notificacao abre. */
    fun info(context: Context, id: Int, title: String, text: String, urgent: Boolean, open: List<String>) {
        val notification = builder(context, if (urgent) CHANNEL_REQUESTS else CHANNEL_RECEIVED)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
        if (open.isNotEmpty()) {
            notification.setContentIntent(
                PendingIntent.getActivity(
                    context,
                    id,
                    Intent(context, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        .putStringArrayListExtra(Opener.EXTRA_OPEN, ArrayList(open)),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        show(context, id, notification)
    }

    /** Barra de progresso do sistema para uma transferencia em segundo plano. */
    fun progress(context: Context, id: Int, title: String, text: String, percent: Int) {
        val notification = builder(context, CHANNEL_PROGRESS)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, percent.coerceIn(0, 100), false)
        try {
            manager(context).notify(id, notification.build())
        } catch (e: SecurityException) {
            // Sem permissao de notificacoes.
        }
    }

    @Suppress("DEPRECATION")
    private fun show(context: Context, id: Int, notification: Notification.Builder) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            notification.setPriority(Notification.PRIORITY_HIGH)
        }
        try {
            manager(context).notify(id, notification.build())
        } catch (e: SecurityException) {
            // Sem permissao de notificacoes: o pedido fica a espera na app.
        }
    }

    fun cancel(context: Context, id: Int) = manager(context).cancel(id)
}

/** Botoes das notificacoes. */
class ActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        when (intent.action) {
            Notifier.ACTION_ACCEPT, Notifier.ACTION_DECLINE -> {
                Notifier.cancel(app, intent.getIntExtra(Notifier.EXTRA_ID, 0))
                DropwithEngine.send(
                    "offerAction",
                    mapOf(
                        "tid" to intent.getStringExtra(Notifier.EXTRA_TID),
                        "accept" to (intent.action == Notifier.ACTION_ACCEPT),
                    ),
                )
            }
            Notifier.ACTION_QUIT -> DropwithEngine.quit(app)
        }
    }
}
