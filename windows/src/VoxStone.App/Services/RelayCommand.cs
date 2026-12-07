using System.Windows.Input;

namespace VoxStone.App.Services;

/// <summary>最小 ICommand 实现，用于托盘图标左键点击等场景。</summary>
internal sealed class RelayCommand : ICommand
{
    private readonly Action _execute;

    public RelayCommand(Action execute) => _execute = execute;

    public event EventHandler? CanExecuteChanged
    {
        add { }
        remove { }
    }

    public bool CanExecute(object? parameter) => true;

    public void Execute(object? parameter) => _execute();
}
