# Dropwith

Transferência de ficheiros na rede local entre Android, Windows e macOS, sem
servidor. Cada dispositivo é cliente e servidor ao mesmo tempo, por isso
funciona Android ↔ PC e PC ↔ PC nos dois sentidos.

Há duas implementações do mesmo protocolo:

| Plataforma | Tecnologia | Onde |
| --- | --- | --- |
| Android | Flutter | `lib/`, `android/` |
| Windows e macOS | .NET 10 + Avalonia | `desktop/` |

**Qualquer alteração ao protocolo tem de ser feita nas duas.** O teste
`test/interop_test.dart` põe um dispositivo Dart a falar com um .NET e falha
se deixarem de se entender.

## Como funciona

1. **Descoberta** — cada dispositivo anuncia-se por UDP multicast
   (`239.255.77.77:48321`). Onde o multicast está bloqueado, usa-se
   "Adicionar por endereço" com o IP mostrado no ecrã do outro dispositivo.
2. **Emparelhamento** — os dois ecrãs mostram um código de 6 dígitos e o
   utilizador confirma que é igual nos dois. Cada lado fica com a impressão
   digital do certificado do outro e um segredo partilhado.
3. **Transferência** — HTTPS directo entre os dois (porta TCP `48321`), com o
   certificado fixado. O destino aceita ou recusa, grava em disco à medida que
   recebe, permite retomar e verifica o SHA-256 no fim.

Os ficheiros recebidos ficam em `Downloads/Dropwith`.

## Estrutura

| Caminho | Conteúdo |
| --- | --- |
| `lib/src/core/` | Protocolo em Dart (`node.dart` é o dispositivo) |
| `lib/src/ui/` | Ecrã e diálogos da app Android |
| `android/.../MainActivity.kt` | Multicast lock e gravação em Downloads |
| `desktop/Dropwith.Core/` | Protocolo em C# (`DropNode.cs` é o dispositivo) |
| `desktop/Dropwith.Desktop/` | Janela Avalonia |
| `desktop/Dropwith.Peer/` | Dispositivo .NET sem interface, para o teste de compatibilidade |
| `desktop/Dropwith.Tests/` | Testes .NET (protocolo e janela) |
| `build-scripts/installer.iss` | Installer Windows (Inno Setup), com regra de firewall |

## Comandos

```sh
# Android
flutter test                    # inclui Dart <-> .NET (precisa do SDK .NET)
flutter build apk

# Desktop
dotnet test desktop/Dropwith.Tests
dotnet run --project desktop/Dropwith.Desktop
desktop/publish.sh              # desktop/publish/win-x64/Dropwith.exe e osx-arm64/Dropwith
desktop/publish.sh win-x86      # outro alvo
```

O `Dropwith.exe` é auto-contido: copia-se e corre, sem instalar o .NET. Sem o
installer, o Windows pergunta pela firewall no primeiro arranque.

## Requisitos de rede

- Os dispositivos têm de se alcançar por IP (sem isolamento de clientes no
  Wi-Fi).
- Porta TCP 48321 de entrada aberta na firewall de cada PC.
- UDP multicast para a descoberta automática (opcional).
