using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Avalonia.Controls;
using Avalonia.Threading;

namespace Dropwith.Desktop;

/// <summary>
/// Avisos do sistema operativo quando a janela nao esta a frente.
/// macOS: Centro de Notificacoes (UNUserNotificationCenter) e salto no Dock.
/// Windows: o botao da barra de tarefas pisca.
/// </summary>
public static class NativeNotifier
{
    /// <summary>O utilizador clicou numa notificacao.</summary>
    public static event Action? Activated;

    /// <summary>
    /// Ha notificacoes do sistema e o utilizador autorizou-as. Se for falso, quem
    /// chama deve mostrar o pedido de outra forma (trazer a janela a frente).
    /// </summary>
    public static bool CanNotify => OperatingSystem.IsMacOS() && Mac.CanNotify;

    public static void Start()
    {
        if (!OperatingSystem.IsMacOS()) return;
        try
        {
            Mac.Start();
        }
        catch (Exception)
        {
            // Sem notificacoes: fica o comportamento de trazer a janela.
        }
    }

    /// <summary>Mostra uma notificacao do sistema. Devolve falso se nao foi possivel.</summary>
    public static bool Show(string title, string body)
    {
        if (!CanNotify) return false;
        try
        {
            return Mac.Show(title, body);
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// <summary>Chama a atencao sem roubar o foco: Dock (macOS) ou barra de tarefas (Windows).</summary>
    public static void RequestAttention(Window window)
    {
        try
        {
            if (OperatingSystem.IsMacOS()) Mac.Bounce();
            else if (OperatingSystem.IsWindows() && window.TryGetPlatformHandle()?.Handle is { } handle)
            {
                var info = new FlashInfo
                {
                    Size = (uint)Marshal.SizeOf<FlashInfo>(),
                    Window = handle,
                    Flags = 3 | 12, // FLASHW_ALL | FLASHW_TIMERNOFG
                    Count = 3,
                };
                FlashWindowEx(ref info);
            }
        }
        catch (Exception)
        {
            // So um aviso visual; sem ele a app funciona na mesma.
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FlashInfo
    {
        public uint Size;
        public nint Window;
        public uint Flags;
        public uint Count;
        public uint Timeout;
    }

    [DllImport("user32.dll")]
    private static extern bool FlashWindowEx(ref FlashInfo info);

    private static void RaiseActivated() => Dispatcher.UIThread.Post(() => Activated?.Invoke());

    /// <summary>Ligacao directa ao runtime Objective-C; sem dependencias.</summary>
    private static unsafe class Mac
    {
        private const string Objc = "/usr/lib/libobjc.A.dylib";

        [DllImport(Objc)]
        private static extern nint objc_getClass(string name);

        [DllImport(Objc)]
        private static extern nint sel_registerName(string name);

        [DllImport(Objc)]
        private static extern nint objc_allocateClassPair(nint super, string name, nint extra);

        [DllImport(Objc)]
        private static extern void objc_registerClassPair(nint cls);

        [DllImport(Objc)]
        private static extern nint objc_getProtocol(string name);

        [DllImport(Objc)]
        [return: MarshalAs(UnmanagedType.I1)]
        private static extern bool class_addProtocol(nint cls, nint protocol);

        [DllImport(Objc)]
        [return: MarshalAs(UnmanagedType.I1)]
        private static extern bool class_addMethod(nint cls, nint sel, nint imp, string types);

        [DllImport(Objc, EntryPoint = "objc_msgSend")]
        private static extern nint Send(nint receiver, nint selector);

        [DllImport(Objc, EntryPoint = "objc_msgSend")]
        private static extern nint Send(nint receiver, nint selector, nint a);

        [DllImport(Objc, EntryPoint = "objc_msgSend")]
        private static extern nint Send(nint receiver, nint selector, nint a, nint b);

        [DllImport(Objc, EntryPoint = "objc_msgSend")]
        private static extern nint Send(nint receiver, nint selector, nint a, nint b, nint c);

        private static nint Sel(string name) => sel_registerName(name);

        private static nint Class(string name) => objc_getClass(name);

        private static nint Text(string value)
        {
            var utf8 = Marshal.StringToCoTaskMemUTF8(value);
            try
            {
                return Send(Send(Class("NSString"), Sel("alloc")), Sel("initWithUTF8String:"), utf8);
            }
            finally
            {
                Marshal.FreeCoTaskMem(utf8);
            }
        }

        private static nint _center;
        private static bool? _granted;
        private static int _next;

        // So com as notificacoes ligadas para a app em Definicoes do Sistema >
        // Notificacoes; desligadas, o sistema responde "not allowed".
        public static bool CanNotify => _center != 0 && _granted == true;

        // Um bloco Objective-C global: { isa, flags, reserved, invoke, descriptor }.
        private static nint Block(nint invoke)
        {
            var descriptor = (nuint*)NativeMemory.AllocZeroed(2, (nuint)sizeof(nuint));
            descriptor[1] = (nuint)(sizeof(nint) * 4);
            var block = (nint*)NativeMemory.AllocZeroed(4, (nuint)sizeof(nint));
            block[0] = NativeLibrary.GetExport(NativeLibrary.Load("/usr/lib/libSystem.B.dylib"), "_NSConcreteGlobalBlock");
            *(int*)(block + 1) = 1 << 28; // BLOCK_IS_GLOBAL
            block[2] = invoke;
            block[3] = (nint)descriptor;
            return (nint)block;
        }

        private static nint InvokeOf(nint block) => ((nint*)block)[2];

        public static void Start()
        {
            // Fora de um .app (dotnet run, testes) nao ha Centro de Notificacoes.
            var bundle = Send(Class("NSBundle"), Sel("mainBundle"));
            if (bundle == 0 || Send(bundle, Sel("bundleIdentifier")) == 0) return;
            NativeLibrary.Load("/System/Library/Frameworks/UserNotifications.framework/UserNotifications");
            var center = Send(Class("UNUserNotificationCenter"), Sel("currentNotificationCenter"));
            if (center == 0) return;

            // Delegado: mostrar tambem com a app activa, e saber dos cliques.
            var cls = objc_allocateClassPair(Class("NSObject"), "DropWithNotificationDelegate", 0);
            if (cls != 0)
            {
                class_addMethod(
                    cls,
                    Sel("userNotificationCenter:willPresentNotification:withCompletionHandler:"),
                    (nint)(delegate* unmanaged[Cdecl]<nint, nint, nint, nint, nint, void>)&WillPresent,
                    "v@:@@@?");
                class_addMethod(
                    cls,
                    Sel("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
                    (nint)(delegate* unmanaged[Cdecl]<nint, nint, nint, nint, nint, void>)&DidReceive,
                    "v@:@@@?");
                var protocol = objc_getProtocol("UNUserNotificationCenterDelegate");
                if (protocol != 0) class_addProtocol(cls, protocol);
                objc_registerClassPair(cls);
                Send(center, Sel("setDelegate:"), Send(Send(cls, Sel("alloc")), Sel("init")));
            }

            // Alerta (4) + som (2). O sistema pergunta ao utilizador na primeira vez.
            Send(
                center,
                Sel("requestAuthorizationWithOptions:completionHandler:"),
                6,
                Block((nint)(delegate* unmanaged[Cdecl]<nint, byte, nint, void>)&Authorized));
            _center = center;
        }

        [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
        private static void Authorized(nint block, byte granted, nint error) => _granted = granted != 0;

        [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
        private static void WillPresent(nint self, nint sel, nint center, nint notification, nint completion)
        {
            // Faixa (16) + lista (8) + som (2).
            ((delegate* unmanaged[Cdecl]<nint, nuint, void>)InvokeOf(completion))(completion, 26);
        }

        [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
        private static void DidReceive(nint self, nint sel, nint center, nint response, nint completion)
        {
            RaiseActivated();
            ((delegate* unmanaged[Cdecl]<nint, void>)InvokeOf(completion))(completion);
        }

        public static bool Show(string title, string body)
        {
            var content = Send(Send(Class("UNMutableNotificationContent"), Sel("alloc")), Sel("init"));
            Send(content, Sel("setTitle:"), Text(title));
            Send(content, Sel("setBody:"), Text(body));
            Send(content, Sel("setSound:"), Send(Class("UNNotificationSound"), Sel("defaultSound")));
            var request = Send(
                Class("UNNotificationRequest"),
                Sel("requestWithIdentifier:content:trigger:"),
                Text($"dropwith-{Interlocked.Increment(ref _next)}"),
                content,
                0);
            Send(_center, Sel("addNotificationRequest:withCompletionHandler:"), request, 0);
            return true;
        }

        public static void Bounce()
        {
            var app = Send(Class("NSApplication"), Sel("sharedApplication"));
            // NSInformationalRequest: um salto, sem insistir.
            if (app != 0) Send(app, Sel("requestUserAttention:"), 10);
        }
    }
}
