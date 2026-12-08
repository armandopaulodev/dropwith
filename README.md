# Dropwith

Transferência de ficheiros na rede local entre Android, Windows e macOS, sem
servidor. Cada dispositivo é cliente e servidor ao mesmo tempo, por isso
funciona Android ↔ PC e PC ↔ PC nos dois sentidos.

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
| `lib/src/core/` | Protocolo, em Dart sem dependências de interface |
| `lib/src/core/node.dart` | O dispositivo: servidor, envio, emparelhamento |
| `lib/src/core/discovery.dart` | Descoberta por multicast |
| `lib/src/core/pairing.dart` | Código de 6 dígitos e segredo partilhado |
| `lib/src/ui/` | Ecrã principal e diálogos |
| `android/.../MainActivity.kt` | Multicast lock e gravação em Downloads |

## Comandos

```sh
flutter test              # dois dispositivos reais a falar em loopback
flutter run -d macos      # ou -d windows
flutter build apk
```

## Requisitos de rede

- Os dispositivos têm de se alcançar por IP (sem isolamento de clientes no
  Wi-Fi).
- Porta TCP 48321 de entrada aberta na firewall de cada PC.
- UDP multicast para a descoberta automática (opcional).
