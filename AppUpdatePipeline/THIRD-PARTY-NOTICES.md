# Third-party notices

## app-packager

Parts of `Modules/AUP.Analysis/AUP.Analysis.psm1` are adapted from app-packager
(`Lib/InstallerAnalysisCommon/InstallerAnalysisCommon.psm1`, https://github.com/jasonulbright/app-packager):
the PE architecture reader, the MSI property reader, the installer-type marker list, the silent-switch
database and the 7-Zip path lookup. Each adapted function says so in a comment.

```
MIT License

Copyright (c) 2026 Jason Ulbright

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## PSAppDeployToolkit

PSADT packages are built with `New-ADTTemplate` from the PSAppDeployToolkit module
(https://psappdeploytoolkit.com, https://github.com/PSAppDeployToolkit/PSAppDeployToolkit), installed
from PSGallery on the packaging machine. PSAppDeployToolkit is licensed under the GNU Lesser General
Public License v3.0. No PSAppDeployToolkit code is included in this repository. Each generated package
contains the toolkit files unmodified, as `New-ADTTemplate` copies them, together with the toolkit's own
license files. Only `Invoke-AppDeployToolkit.ps1`, the per-application script the toolkit provides as a
template to edit, is changed.
