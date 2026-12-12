// Backup Prospector launcher: a small Windows exe that runs the embedded BackupProspector.ps1 in Windows PowerShell 5.1
// (built into Windows 10 and 11), in-process, on an STA thread, with no console window.
// Built by build\build.ps1 with the .NET Framework C# compiler; the version attributes are added there.
using System;
using System.IO;
using System.Reflection;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Threading;
using System.Windows.Forms;

static class Program {
  [STAThread]
  static int Main(string[] args) {
    try {
      string script;
      using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("BackupProspector.ps1"))
      using (var r = new StreamReader(s)) { script = r.ReadToEnd(); }
      Environment.SetEnvironmentVariable("BP_EXE", Assembly.GetExecutingAssembly().Location);
      var iss = InitialSessionState.CreateDefault();
      // lets Windows' own modules (Storage: Get-Volume, Get-PhysicalDisk) load whatever the PC's script policy is; affects this process only
      iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
      using (var rs = RunspaceFactory.CreateRunspace(iss)) {
        rs.ApartmentState = ApartmentState.STA;
        rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
        rs.Open();
        using (var ps = PowerShell.Create()) {
          ps.Runspace = rs;
          ps.AddScript(script);
          ps.Invoke();
          if (ps.HadErrors && ps.Streams.Error.Count > 0 && Environment.GetEnvironmentVariable("BP_SNAPSHOT") == null) {
            var e = ps.Streams.Error[0];
            // errors inside the running window are handled there; only a failure to start is shown here
            if (Application.OpenForms.Count == 0 && e.InvocationInfo != null && e.CategoryInfo.Category != ErrorCategory.NotSpecified) {
              MessageBox.Show("Backup Prospector could not start:\r\n\r\n" + e.ToString(), "Backup Prospector", MessageBoxButtons.OK, MessageBoxIcon.Error);
              return 1;
            }
          }
        }
      }
      return 0;
    } catch (Exception ex) {
      MessageBox.Show("Backup Prospector could not start:\r\n\r\n" + ex.Message, "Backup Prospector", MessageBoxButtons.OK, MessageBoxIcon.Error);
      return 1;
    }
  }
}
