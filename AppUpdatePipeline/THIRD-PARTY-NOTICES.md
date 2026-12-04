# Third-party notices

## app-packager

Parts of `Modules/AUP.Analysis/AUP.Analysis.psm1` are adapted from app-packager
(`Lib/InstallerAnalysisCommon/InstallerAnalysisCommon.psm1`, https://github.com/jasonulbright/app-packager):
the PE architecture reader, the MSI property reader, the installer-type marker list, the silent-switch
database and the 7-Zip path lookup. Each adapted function says so in a comment.

`Modules/AUP.Vulnerability/cpe-seed.json` holds the `Vendor`, `App`, `CMName`, `CPE` and `ArpName` header
fields of app-packager's packager scripts (`Packagers/package-*.ps1`, commit
c9819d0204d01a631fb4e013b3af7c4c24095475), used as seed data for matching apps to CPE names.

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

## GUI libraries in `Lib/`

The window (`Start-AppUpdatePipeline.ps1`) uses three unmodified .NET Framework assemblies from nuget.org. Each package's SHA512 was checked against the hash nuget.org publishes, and each DLL carries a valid Authenticode signature. They depend on nothing else outside the .NET Framework.

| File | Package | Build | Signed by | SHA256 |
|---|---|---|---|---|
| `MahApps.Metro.dll` | MahApps.Metro 2.4.10 | lib/net47 | Jan Karger | `02006A3C2E834B33F7D60EB73713612095DFC0CEF3A8E8EEF748D2732567E14C` |
| `ControlzEx.dll` | ControlzEx 4.4.0 | lib/net462 | Jan Karger | `F15D89D9720EEDB94C09B1DB32CA6A514E9EFF2906DA91396FFD7F877714911E` |
| `Microsoft.Xaml.Behaviors.dll` | Microsoft.Xaml.Behaviors.Wpf 1.1.39 | lib/net45 | Microsoft | `B864DA9D88414877CEA9B1A016146265A5FB9D0E12F4DBB1DCCC0CC998119A54` |

### MahApps.Metro (https://github.com/MahApps/MahApps.Metro)

```
MIT License

Copyright (c) .NET Foundation and Contributors. All rights reserved.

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

### ControlzEx (https://github.com/ControlzEx/ControlzEx)

```
The MIT License (MIT)

Copyright (c) 2015-2019 Jan Karger, Bastian Schmidt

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

### Microsoft.Xaml.Behaviors.Wpf (https://github.com/microsoft/XamlBehaviorsWpf)

```
The MIT License (MIT)

Copyright (c) 2015 Microsoft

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
