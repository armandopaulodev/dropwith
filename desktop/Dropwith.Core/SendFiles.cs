namespace Dropwith.Core;

public static class SendFiles
{
    /// <summary>
    /// Converte caminhos escolhidos ou arrastados em ficheiros a enviar. Uma
    /// pasta e percorrida por inteiro e os ficheiros mantem o caminho relativo
    /// (comecando pelo nome da pasta), para o destino recriar a estrutura.
    /// </summary>
    public static List<SendItem> Collect(IEnumerable<string> paths)
    {
        var items = new List<SendItem>();
        foreach (var path in paths)
        {
            if (File.Exists(path))
            {
                items.Add(new SendItem(path, Path.GetFileName(path)));
            }
            else if (Directory.Exists(path))
            {
                var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
                var rootName = Path.GetFileName(root);
                var options = new EnumerationOptions
                {
                    RecurseSubdirectories = true,
                    IgnoreInaccessible = true,
                    // Sem seguir ligacoes simbolicas, para nao sair da pasta.
                    AttributesToSkip = FileAttributes.ReparsePoint,
                };
                var found = Directory.EnumerateFiles(root, "*", options)
                    .Select(file => new SendItem(
                        file,
                        rootName + "/" + Path.GetRelativePath(root, file).Replace('\\', '/')))
                    .OrderBy(item => item.Name, StringComparer.Ordinal);
                items.AddRange(found);
            }
        }
        return items;
    }
}
