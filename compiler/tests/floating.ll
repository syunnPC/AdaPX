; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@input = internal global double 1.250000e+00

define internal double @calculate(ptr %source) noinline {
entry:
  %value = load volatile double, ptr %source
  %sum = fadd double %value, 2.500000e+00
  %result = fdiv double %sum, 1.500000e+00
  ret double %result
}

define i32 @main() {
entry:
  %wide = call double @calculate(ptr @input)
  %narrow = fptrunc double %wide to float
  %negative = fneg float %narrow
  %integer = sitofp i16 -7 to float
  %positive = fsub float %negative, %integer
  %multiply = fmul float %positive, 2.500000e+00
  %result = fptosi float %multiply to i32
  %extended = fpext float %positive to double
  %matched = fcmp oeq double %extended, 4.500000e+00
  %output = select i1 %matched, i32 %result, i32 0
  ret i32 %output
}
